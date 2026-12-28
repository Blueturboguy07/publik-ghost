//! publik ghost core: pairs with the phone it runs on, opens a developer
//! tunnel, and drives the location simulation service.

use std::ffi::{CStr, CString, c_char};
use std::net::{IpAddr, SocketAddr};
use std::path::{Path, PathBuf};
use std::sync::Mutex;
use std::time::Duration;

use idevice::dvt::location_simulation::LocationSimulationClient;
use idevice::dvt::remote_server::RemoteServerClient;
use idevice::lockdown::LockdownClient;
use idevice::mobile_image_mounter::ImageMounter;
use idevice::remote_pairing::errors::RemotePairingError;
use idevice::remote_pairing::{
    PairableHost, PairableHostInfo, RemotePairingClient, RpPairingFile, RpPairingSocket,
    connect_tls_psk_tunnel_native,
};
use idevice::rsd::RsdHandshake;
use idevice::tcp::handle::AdapterHandle;
use idevice::core_device_proxy::CoreDeviceProxy;
use idevice::pairing_file::PairingFile;
use idevice::provider::TcpProvider;
use idevice::{IdeviceError, IdeviceService, RsdService};
use tokio::sync::{mpsc, oneshot, watch};

const HOST_NAME: &str = "publik-ghost";
const LOCKDOWN_FILE: &str = "lockdown.plist";
const CONNECT_TIMEOUT: Duration = Duration::from_secs(6);
const PAIR_TIMEOUT: Duration = Duration::from_secs(90);
const REASSERT_EVERY: Duration = Duration::from_secs(5);

static SESSION: Mutex<Option<mpsc::Sender<Command>>> = Mutex::new(None);

type Reply = oneshot::Sender<Result<(), Failure>>;

enum Command {
    Set(f64, f64, Reply),
    Clear(Reply),
    Stop,
}

/// An error with a short code that the app maps to one line of text.
#[derive(Debug, Clone, PartialEq)]
pub struct Failure {
    pub code: &'static str,
    pub message: String,
}

impl Failure {
    fn new(code: &'static str, message: impl ToString) -> Self {
        Self {
            code,
            message: message.to_string(),
        }
    }
    fn encode(&self) -> String {
        format!("{}|{}", self.code, self.message)
    }
}

pub fn valid_coordinate(latitude: f64, longitude: f64) -> bool {
    latitude.is_finite()
        && longitude.is_finite()
        && (-90.0..=90.0).contains(&latitude)
        && (-180.0..=180.0).contains(&longitude)
}

struct Link {
    adapter: AdapterHandle,
    handshake: RsdHandshake,
    rsd_port: u16,
}

/// One step on an open connection. The iPhone answers at once, or something is
/// wrong with the connection. That says nothing about the saved pairing.
async fn answer<T>(
    step: impl Future<Output = Result<T, IdeviceError>>,
) -> Result<Result<T, IdeviceError>, Failure> {
    match tokio::time::timeout(CONNECT_TIMEOUT, step).await {
        Ok(Err(e)) if !is_refusal(&e) => Err(Failure::new("dropped", format!("{e:?}"))),
        Ok(result) => Ok(result),
        Err(_) => Err(Failure::new("dropped", "timeout")),
    }
}

/// The two answers of a device that does not accept the pairing: a TLV error in
/// pair-verify, and the event `pairingRejectedWithError`.
fn is_refusal(error: &IdeviceError) -> bool {
    matches!(
        error,
        IdeviceError::RemotePairing(
            RemotePairingError::PairVerifyFailed | RemotePairingError::PairingRejected(_)
        )
    )
}

/// Pair (or verify the saved pairing), then open the tunnel and read the
/// service list. The app deletes the saved pairing when the code is "pairing".
async fn open_link(pairing_path: &Path, addr: SocketAddr) -> Result<Link, Failure> {
    // A lockdown pairing record from a computer (one USB pairing) takes
    // priority: iOS before 27 does not let an app pair with its own phone.
    let lockdown_path = pairing_path.with_file_name(LOCKDOWN_FILE);
    if let Ok(pairing_file) = PairingFile::read_from_file(&lockdown_path) {
        return open_link_lockdown(pairing_file, addr.ip()).await;
    }

    let stream = tokio::time::timeout(CONNECT_TIMEOUT, tokio::net::TcpStream::connect(addr))
        .await
        .map_err(|_| Failure::new("unreachable", "timeout"))?
        .map_err(|e| Failure::new("unreachable", e))?;

    let mut pairing = match RpPairingFile::read_from_file(pairing_path).await {
        Ok(file) => file,
        Err(_) => RpPairingFile::generate(HOST_NAME),
    };

    let mut client = RemotePairingClient::new(RpPairingSocket::new(stream), HOST_NAME);
    // Not `client.connect`: it sends a pairing request after each error, so the
    // error of the request hides the first one.
    let verified = answer(async {
        client.attempt_pair_verify().await?;
        client.validate_pairing(&mut pairing).await
    })
    .await?;
    if let Err(refusal) = verified {
        let refused = |e: String| Failure::new("pairing", format!("{refusal:?}, then {e}"));
        tokio::time::timeout(
            PAIR_TIMEOUT,
            client.pair(&mut pairing, async || "000000".to_string()),
        )
        .await
        .map_err(|_| refused("timeout".into()))?
        .map_err(|e| refused(format!("{e:?}")))?;
        pairing
            .write_to_file(pairing_path)
            .await
            .map_err(|e| Failure::new("pairing", e))?;
    }

    let tunnel_port = answer(client.create_tcp_listener())
        .await?
        .map_err(|e| Failure::new("dropped", format!("{e:?}")))?;
    let tunnel_addr = SocketAddr::new(addr.ip(), tunnel_port);
    let tunnel_stream =
        tokio::time::timeout(CONNECT_TIMEOUT, tokio::net::TcpStream::connect(tunnel_addr))
            .await
            .map_err(|_| Failure::new("unreachable", "tunnel timeout"))?
            .map_err(|e| Failure::new("unreachable", e))?;
    let tunnel = answer(connect_tls_psk_tunnel_native(tunnel_stream, client.encryption_key()))
        .await?
        .map_err(|e| Failure::new("dropped", format!("{e:?}")))?;

    let client_ip: IpAddr = tunnel
        .info
        .client_address
        .parse()
        .map_err(|e| Failure::new("unreachable", format!("{e:?}")))?;
    let server_ip: IpAddr = tunnel
        .info
        .server_address
        .parse()
        .map_err(|e| Failure::new("unreachable", format!("{e:?}")))?;
    let mtu = tunnel.info.mtu as usize;
    let rsd_port = tunnel.info.server_rsd_port;

    let mut adapter =
        idevice::tcp::adapter::Adapter::new(Box::new(tunnel.into_inner()), client_ip, server_ip);
    adapter.set_mss(mtu.clamp(1280, 8192) - 60);
    let mut adapter = adapter.to_async_handle();
    let handshake = read_services(&mut adapter, rsd_port).await?;

    Ok(Link {
        adapter,
        handshake,
        rsd_port,
    })
}

/// The path for a phone that a computer paired: lockdown session, then the
/// CoreDeviceProxy service gives the same developer tunnel.
async fn open_link_lockdown(pairing_file: PairingFile, ip: IpAddr) -> Result<Link, Failure> {
    let provider = TcpProvider {
        addr: ip,
        scope_id: None,
        pairing_file,
        label: HOST_NAME.to_string(),
    };
    let proxy = tokio::time::timeout(PAIR_TIMEOUT, CoreDeviceProxy::connect(&provider))
        .await
        .map_err(|_| Failure::new("unreachable", "lockdown timeout"))?
        .map_err(|e| match e {
            IdeviceError::Socket(_) => Failure::new("unreachable", format!("{e:?}")),
            _ => Failure::new("pairing", format!("{e:?}")),
        })?;
    let rsd_port = proxy.tunnel_info().server_rsd_port;
    let mut adapter = proxy
        .create_software_tunnel()
        .map_err(|e| Failure::new("unreachable", format!("{e:?}")))?
        .to_async_handle();
    let handshake = read_services(&mut adapter, rsd_port).await?;
    Ok(Link {
        adapter,
        handshake,
        rsd_port,
    })
}

async fn read_services(adapter: &mut AdapterHandle, rsd_port: u16) -> Result<RsdHandshake, Failure> {
    let stream = adapter
        .connect(rsd_port)
        .await
        .map_err(|e| Failure::new("unreachable", format!("{e:?}")))?;
    RsdHandshake::new(stream)
        .await
        .map_err(|e| Failure::new("unreachable", format!("{e:?}")))
}

/// Mount the developer image. The location service does not exist without it.
async fn mount_image(link: &mut Link, image_dir: &Path) -> Result<(), Failure> {
    let fail = |e: IdeviceError| Failure::new("image", format!("{e:?}"));

    let mut mounter = ImageMounter::connect_rsd(&mut link.adapter, &mut link.handshake)
        .await
        .map_err(fail)?;

    if !mounter.query_developer_mode_status().await.unwrap_or(true) {
        return Err(Failure::new("devmode", "Developer Mode is off"));
    }
    if !mounter.copy_devices().await.map_err(fail)?.is_empty() {
        return Ok(());
    }

    let read = async |name: &str| {
        tokio::fs::read(image_dir.join(name))
            .await
            .map_err(|e| Failure::new("image", format!("{name}: {e}")))
    };
    let image = read("Image.dmg").await?;
    let trust_cache = read("Image.dmg.trustcache").await?;
    let manifest = read("BuildManifest.plist").await?;

    let mut lockdown = LockdownClient::connect_rsd(&mut link.adapter, &mut link.handshake)
        .await
        .map_err(fail)?;
    let chip_id = lockdown
        .get_value(Some("UniqueChipID"), None)
        .await
        .map_err(fail)?
        .as_unsigned_integer()
        .ok_or_else(|| Failure::new("image", "no chip id"))?;

    mounter
        .mount_personalized_rsd(
            &mut link.adapter,
            &mut link.handshake,
            image,
            trust_cache,
            &manifest,
            None,
            chip_id,
        )
        .await
        .map_err(fail)?;

    link.handshake = read_services(&mut link.adapter, link.rsd_port).await?;
    Ok(())
}

async fn open_instruments(
    link: &mut Link,
) -> Result<RemoteServerClient<Box<dyn idevice::ReadWrite>>, IdeviceError> {
    let mut server =
        RemoteServerClient::connect_rsd(&mut link.adapter, &mut link.handshake).await?;
    server.read_message(0).await?;
    Ok(server)
}

/// Owns the device connection. The simulated location stays active only
/// while this task holds the connection open.
async fn run_session(
    pairing_path: PathBuf,
    addr: SocketAddr,
    image_dir: PathBuf,
    ready: oneshot::Sender<Result<(), Failure>>,
    mut commands: mpsc::Receiver<Command>,
) {
    let mut link = match open_link(&pairing_path, addr).await {
        Ok(link) => link,
        Err(e) => {
            let _ = ready.send(Err(e));
            return;
        }
    };

    let mut server = match open_instruments(&mut link).await {
        Ok(server) => server,
        Err(_) => {
            if let Err(e) = mount_image(&mut link, &image_dir).await {
                let _ = ready.send(Err(e));
                return;
            }
            match open_instruments(&mut link).await {
                Ok(server) => server,
                Err(e) => {
                    let _ = ready.send(Err(Failure::new("image", format!("{e:?}"))));
                    return;
                }
            }
        }
    };

    let mut location = match LocationSimulationClient::new(&mut server).await {
        Ok(location) => location,
        Err(e) => {
            let _ = ready.send(Err(Failure::new("image", format!("{e:?}"))));
            return;
        }
    };
    let _ = ready.send(Ok(()));

    let mut target: Option<(f64, f64)> = None;
    let mut tick = tokio::time::interval(REASSERT_EVERY);
    loop {
        tokio::select! {
            command = commands.recv() => match command {
                Some(Command::Set(latitude, longitude, reply)) => {
                    let result = location
                        .set(latitude, longitude)
                        .await
                        .map_err(|e| Failure::new("lost", format!("{e:?}")));
                    let failed = result.is_err();
                    if !failed {
                        target = Some((latitude, longitude));
                    }
                    let _ = reply.send(result);
                    if failed {
                        break;
                    }
                }
                Some(Command::Clear(reply)) => {
                    target = None;
                    let result = location
                        .clear()
                        .await
                        .map_err(|e| Failure::new("lost", format!("{e:?}")));
                    let failed = result.is_err();
                    let _ = reply.send(result);
                    if failed {
                        break;
                    }
                }
                Some(Command::Stop) | None => {
                    if target.is_some() {
                        let _ = location.clear().await;
                    }
                    break;
                }
            },
            _ = tick.tick() => {
                if let Some((latitude, longitude)) = target
                    && location.set(latitude, longitude).await.is_err()
                {
                    break;
                }
            }
        }
    }
    *SESSION.lock().unwrap() = None;
}

pub fn connect(pairing_path: &str, host: &str, port: u16, image_dir: &str) -> Result<(), Failure> {
    let ip: IpAddr = host
        .parse()
        .map_err(|_| Failure::new("invalid", "bad host"))?;
    disconnect();

    let (sender, receiver) = mpsc::channel(8);
    let (ready_tx, ready_rx) = oneshot::channel();
    let pairing_path = PathBuf::from(pairing_path);
    let image_dir = PathBuf::from(image_dir);
    let addr = SocketAddr::new(ip, port);
    // The session future is not Send, so it gets its own thread and runtime.
    std::thread::Builder::new()
        .name("ghost-session".into())
        .spawn(move || {
            match tokio::runtime::Builder::new_current_thread()
                .enable_all()
                .build()
            {
                Ok(runtime) => runtime.block_on(run_session(
                    pairing_path,
                    addr,
                    image_dir,
                    ready_tx,
                    receiver,
                )),
                Err(e) => {
                    let _ = ready_tx.send(Err(Failure::new("lost", e)));
                }
            }
        })
        .map_err(|e| Failure::new("lost", e))?;
    ready_rx
        .blocking_recv()
        .map_err(|_| Failure::new("lost", "session ended"))??;
    *SESSION.lock().unwrap() = Some(sender);
    Ok(())
}

fn send(make: impl FnOnce(Reply) -> Command) -> Result<(), Failure> {
    let sender = SESSION
        .lock()
        .unwrap()
        .clone()
        .ok_or_else(|| Failure::new("lost", "not connected"))?;
    let (reply_tx, reply_rx) = oneshot::channel();
    sender
        .blocking_send(make(reply_tx))
        .map_err(|_| Failure::new("lost", "session ended"))?;
    reply_rx
        .blocking_recv()
        .map_err(|_| Failure::new("lost", "session ended"))?
}

pub fn set(latitude: f64, longitude: f64) -> Result<(), Failure> {
    if !valid_coordinate(latitude, longitude) {
        return Err(Failure::new("invalid", "bad coordinate"));
    }
    send(|reply| Command::Set(latitude, longitude, reply))
}

pub fn clear() -> Result<(), Failure> {
    send(Command::Clear)
}

pub fn disconnect() {
    if let Some(sender) = SESSION.lock().unwrap().take() {
        let _ = sender.try_send(Command::Stop);
    }
}

pub fn is_connected() -> bool {
    SESSION
        .lock()
        .unwrap()
        .as_ref()
        .is_some_and(|sender| !sender.is_closed())
}

// ---- Pairing ----
//
// iOS 27 pairs in the other direction: the app advertises itself as a
// "pairable host", the person selects it in Settings > Privacy & Security >
// Developer Mode, and the iPhone connects to the app. A pairing request that
// the app sends to the iPhone gets "connection reset".

/// The model that the iPhone shows. iOS accepts only a computer here.
const HOST_MODEL: &str = "Mac17,7";
const PAIR_WINDOW: Duration = Duration::from_secs(15 * 60);
const PAIR_ATTEMPT: Duration = Duration::from_secs(180);

struct PairSetup {
    listener: std::net::TcpListener,
    file: RpPairingFile,
    info: PairableHostInfo,
}

static PAIR_SETUP: Mutex<Option<PairSetup>> = Mutex::new(None);
static PAIR_CANCEL: Mutex<Option<watch::Sender<bool>>> = Mutex::new(None);
/// The code to type in Settings, while an attempt needs one.
static PAIR_PIN: Mutex<Option<String>> = Mutex::new(None);
/// Why the last attempt failed.
static PAIR_NOTE: Mutex<Option<String>> = Mutex::new(None);

/// Opens the listener. Returns the port, the service name and the TXT records
/// that the app must advertise as `_remotepairing-pairable-host._tcp`:
/// one line each, the records as `key=value`.
pub fn pair_open(name: &str) -> Result<String, Failure> {
    pair_cancel();
    let listener = std::net::TcpListener::bind("[::]:0")
        .or_else(|_| std::net::TcpListener::bind("0.0.0.0:0"))
        .map_err(|e| Failure::new("unreachable", e))?;
    listener
        .set_nonblocking(true)
        .map_err(|e| Failure::new("unreachable", e))?;
    let port = listener
        .local_addr()
        .map_err(|e| Failure::new("unreachable", e))?
        .port();
    let file = RpPairingFile::generate(name);
    let info = PairableHostInfo::generate(name, HOST_MODEL);
    let mut lines = vec![port.to_string(), file.identifier.clone()];
    for (key, value) in info.mdns_txt_records(&file.identifier) {
        lines.push(format!("{key}={value}"));
    }
    *PAIR_PIN.lock().unwrap() = None;
    *PAIR_NOTE.lock().unwrap() = None;
    *PAIR_SETUP.lock().unwrap() = Some(PairSetup {
        listener,
        file,
        info,
    });
    Ok(lines.join("\n"))
}

/// Waits for the iPhone to connect and pair, then saves the pairing file.
/// The first attempt needs no code. If it fails, the next attempts use a code.
pub fn pair_wait(pairing_path: &str) -> Result<(), Failure> {
    let setup = PAIR_SETUP
        .lock()
        .unwrap()
        .take()
        .ok_or_else(|| Failure::new("invalid", "pairing is not open"))?;
    let (cancel_tx, mut cancel_rx) = watch::channel(false);
    *PAIR_CANCEL.lock().unwrap() = Some(cancel_tx);
    let path = PathBuf::from(pairing_path);
    let runtime = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .map_err(|e| Failure::new("lost", e))?;
    let result = runtime.block_on(async move {
        let PairSetup {
            listener,
            mut file,
            info,
        } = setup;
        let listener = tokio::net::TcpListener::from_std(listener)
            .map_err(|e| Failure::new("unreachable", e))?;
        let deadline = tokio::time::Instant::now() + PAIR_WINDOW;
        let mut use_code = false;
        loop {
            let stream = tokio::select! {
                accepted = listener.accept() => accepted.map_err(|e| Failure::new("unreachable", e))?.0,
                _ = cancel_rx.changed() => return Err(Failure::new("cancelled", "cancelled")),
                _ = tokio::time::sleep_until(deadline) => return Err(Failure::new("pairing", "timeout")),
            };
            let mut info = info.clone();
            info.allows_pinless_pairing = !use_code;
            let mut host = PairableHost::new(RpPairingSocket::new_device(stream), info);
            let attempt = host.accept(&mut file, |pin| async move {
                if use_code {
                    *PAIR_PIN.lock().unwrap() = Some(pin);
                }
            });
            let outcome = tokio::select! {
                outcome = tokio::time::timeout(PAIR_ATTEMPT, attempt) => outcome,
                _ = cancel_rx.changed() => return Err(Failure::new("cancelled", "cancelled")),
            };
            *PAIR_PIN.lock().unwrap() = None;
            match outcome {
                Ok(Ok(_)) => break,
                Ok(Err(e)) => *PAIR_NOTE.lock().unwrap() = Some(format!("{e:?}")),
                Err(_) => *PAIR_NOTE.lock().unwrap() = Some("attempt timeout".into()),
            }
            use_code = true;
        }
        if let Some(parent) = path.parent() {
            let _ = std::fs::create_dir_all(parent);
        }
        file.write_to_file(&path)
            .await
            .map_err(|e| Failure::new("pairing", format!("{e:?}")))
    });
    *PAIR_CANCEL.lock().unwrap() = None;
    *PAIR_PIN.lock().unwrap() = None;
    result
}

pub fn pair_cancel() {
    *PAIR_SETUP.lock().unwrap() = None;
    if let Some(cancel) = PAIR_CANCEL.lock().unwrap().take() {
        let _ = cancel.send(true);
    }
}

// ---- C interface ----

fn string_to_c(text: Option<String>) -> *mut c_char {
    text.and_then(|t| CString::new(t.replace('\0', " ")).ok())
        .map(CString::into_raw)
        .unwrap_or(std::ptr::null_mut())
}

/// Returns `ok|port\nname\nkey=value...` or `code|message`.
/// # Safety
/// `name` must be a valid C string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn ghost_pair_open(name: *const c_char) -> *mut c_char {
    let result = unsafe { text(name) }.and_then(pair_open);
    string_to_c(Some(match result {
        Ok(lines) => format!("ok|{lines}"),
        Err(e) => e.encode(),
    }))
}

/// Blocks until the iPhone pairs. Returns NULL on success.
/// # Safety
/// `pairing_path` must be a valid C string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn ghost_pair_wait(pairing_path: *const c_char) -> *mut c_char {
    to_c(unsafe { text(pairing_path) }.and_then(pair_wait))
}

/// The code to type in Settings, or NULL.
#[unsafe(no_mangle)]
pub extern "C" fn ghost_pair_pin() -> *mut c_char {
    string_to_c(PAIR_PIN.lock().unwrap().clone())
}

/// Why the last pairing attempt failed, or NULL.
#[unsafe(no_mangle)]
pub extern "C" fn ghost_pair_note() -> *mut c_char {
    string_to_c(PAIR_NOTE.lock().unwrap().clone())
}

#[unsafe(no_mangle)]
pub extern "C" fn ghost_pair_cancel() {
    pair_cancel()
}

fn to_c(result: Result<(), Failure>) -> *mut c_char {
    match result {
        Ok(()) => std::ptr::null_mut(),
        Err(e) => CString::new(e.encode().replace('\0', " "))
            .map(CString::into_raw)
            .unwrap_or(std::ptr::null_mut()),
    }
}

unsafe fn text<'a>(pointer: *const c_char) -> Result<&'a str, Failure> {
    if pointer.is_null() {
        return Err(Failure::new("invalid", "null argument"));
    }
    unsafe { CStr::from_ptr(pointer) }
        .to_str()
        .map_err(|_| Failure::new("invalid", "bad text"))
}

/// # Safety
/// The three pointers must be valid C strings.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn ghost_connect(
    pairing_path: *const c_char,
    host: *const c_char,
    port: u16,
    image_dir: *const c_char,
) -> *mut c_char {
    let run = || {
        let (pairing_path, host, image_dir) =
            unsafe { (text(pairing_path)?, text(host)?, text(image_dir)?) };
        connect(pairing_path, host, port, image_dir)
    };
    to_c(run())
}

#[unsafe(no_mangle)]
pub extern "C" fn ghost_set(latitude: f64, longitude: f64) -> *mut c_char {
    to_c(set(latitude, longitude))
}

#[unsafe(no_mangle)]
pub extern "C" fn ghost_clear() -> *mut c_char {
    to_c(clear())
}

#[unsafe(no_mangle)]
pub extern "C" fn ghost_disconnect() {
    disconnect()
}

#[unsafe(no_mangle)]
pub extern "C" fn ghost_is_connected() -> bool {
    is_connected()
}

/// # Safety
/// `s` must come from this library, and the caller must free it only once.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn ghost_free_string(s: *mut c_char) {
    if !s.is_null() {
        drop(unsafe { CString::from_raw(s) });
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn rejects_bad_coordinates() {
        assert!(valid_coordinate(41.88, -87.63));
        assert!(!valid_coordinate(91.0, 0.0));
        assert!(!valid_coordinate(0.0, 181.0));
        assert!(!valid_coordinate(f64::NAN, 0.0));
    }

    #[test]
    fn commands_fail_without_a_session() {
        assert_eq!(set(41.88, -87.63).unwrap_err().code, "lost");
        assert_eq!(clear().unwrap_err().code, "lost");
        assert_eq!(set(200.0, 0.0).unwrap_err().code, "invalid");
        assert!(!is_connected());
    }

    #[test]
    fn pairing_opens_a_port_and_stops_on_cancel() {
        let lines = pair_open("publik ghost").unwrap();
        let lines: Vec<&str> = lines.split('\n').collect();
        assert!(lines[0].parse::<u16>().unwrap() > 0);
        assert!(!lines[1].is_empty());
        assert!(lines.contains(&"name=publik ghost"));
        assert!(lines.iter().any(|l| l.starts_with("authTag=")));
        let path = std::env::temp_dir().join("ghostcore-test-pair.plist");
        let waiter = std::thread::spawn(move || pair_wait(path.to_str().unwrap()));
        while PAIR_CANCEL.lock().unwrap().is_none() {
            std::thread::sleep(Duration::from_millis(10));
        }
        pair_cancel();
        assert_eq!(waiter.join().unwrap().unwrap_err().code, "cancelled");
        assert_eq!(pair_wait("x").unwrap_err().code, "invalid");
    }

    #[test]
    fn connect_reports_unreachable_when_nothing_listens() {
        let dir = std::env::temp_dir();
        let pairing = dir.join("ghostcore-test-pairing.plist");
        let error = connect(pairing.to_str().unwrap(), "127.0.0.1", 9, dir.to_str().unwrap())
            .unwrap_err();
        assert_eq!(error.code, "unreachable");
        assert_eq!(connect("x", "not-an-ip", 1, "x").unwrap_err().code, "invalid");
    }
}
