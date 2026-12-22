//! The app's end of the "publik ghost" tunnel in the WireGuard app.
//!
//! A free Apple ID cannot sign a packet tunnel, so an app installed with one
//! cannot start its own (`Tunnel/`). WireGuard brings the tunnel instead. It
//! sends each packet for `PEER` here, over UDP inside the phone. This end
//! swaps the two addresses and sends the packet back, as `PacketLoop` does.

use std::io::ErrorKind;
use std::net::{Ipv4Addr, SocketAddr, UdpSocket};
use std::path::Path;
use std::sync::Mutex;
use std::time::Duration;

use base64::{Engine, engine::general_purpose::STANDARD};
use boringtun::noise::{Tunn, TunnResult};
use boringtun::x25519::{PublicKey, StaticSecret};

use crate::Failure;

const DEVICE: Ipv4Addr = Ipv4Addr::new(10, 7, 0, 0);
const PEER: Ipv4Addr = Ipv4Addr::new(10, 7, 0, 1);
const PORT: u16 = 51987;
/// Larger than any packet of the tunnel, plus the WireGuard header.
const BUFFER: usize = 65535 + 32;

/// The two private keys. Each install makes its own.
struct Keys {
    app: StaticSecret,
    wireguard: StaticSecret,
}

impl Keys {
    fn load(path: &Path) -> Result<Self, Failure> {
        let bytes = match std::fs::read(path) {
            Ok(bytes) if bytes.len() == 64 => bytes,
            _ => {
                let mut new = [0u8; 64];
                getrandom::fill(&mut new).map_err(|e| Failure::new("loopback", e))?;
                std::fs::write(path, new).map_err(|e| Failure::new("loopback", e))?;
                new.to_vec()
            }
        };
        let key = |part: &[u8]| StaticSecret::from(<[u8; 32]>::try_from(part).unwrap());
        Ok(Self {
            app: key(&bytes[..32]),
            wireguard: key(&bytes[32..]),
        })
    }
}

/// The file that the person adds to the WireGuard app.
pub fn config(keys: &Path) -> Result<String, Failure> {
    let keys = Keys::load(keys)?;
    let private = STANDARD.encode(keys.wireguard.to_bytes());
    let public = STANDARD.encode(PublicKey::from(&keys.app).to_bytes());
    Ok(format!(
        "[Interface]\nPrivateKey = {private}\nAddress = {DEVICE}/32\n\n\
         [Peer]\nPublicKey = {public}\nAllowedIPs = {PEER}/32\nEndpoint = 127.0.0.1:{PORT}\n"
    ))
}

static RUNNING: Mutex<bool> = Mutex::new(false);

/// Starts this end. It runs until the app ends. A second call does nothing.
pub fn start(keys: &Path) -> Result<(), Failure> {
    let mut running = RUNNING.lock().unwrap();
    if *running {
        return Ok(());
    }
    let keys = Keys::load(keys)?;
    let socket = bind().map_err(|e| Failure::new("loopback", e))?;
    std::thread::spawn(move || {
        let mut tunnel = Tunn::new(
            keys.app,
            PublicKey::from(&keys.wireguard),
            None,
            None,
            0,
            None,
        );
        let mut socket = Some(socket);
        loop {
            // iOS can close the socket while the app is in the background.
            match socket.take().map_or_else(bind, Ok) {
                Ok(open) => serve(&open, &mut tunnel),
                Err(_) => std::thread::sleep(Duration::from_millis(200)),
            }
        }
    });
    *running = true;
    Ok(())
}

fn bind() -> std::io::Result<UdpSocket> {
    let socket = UdpSocket::bind((Ipv4Addr::LOCALHOST, PORT))?;
    socket.set_read_timeout(Some(Duration::from_millis(250)))?;
    Ok(socket)
}

/// Answers packets until the socket fails.
fn serve(socket: &UdpSocket, tunnel: &mut Tunn) {
    let mut datagram = vec![0u8; BUFFER];
    let mut out = vec![0u8; BUFFER];
    let mut sealed = vec![0u8; BUFFER];
    let mut wireguard: Option<SocketAddr> = None;
    loop {
        let (size, from) = match socket.recv_from(&mut datagram) {
            Ok(received) => received,
            Err(e) if matches!(e.kind(), ErrorKind::WouldBlock | ErrorKind::TimedOut) => {
                if let (TunnResult::WriteToNetwork(bytes), Some(to)) =
                    (tunnel.update_timers(&mut out), wireguard)
                {
                    let _ = socket.send_to(bytes, to);
                }
                continue;
            }
            Err(e) if e.kind() == ErrorKind::Interrupted => continue,
            Err(_) => return,
        };
        let mut input = &datagram[..size];
        loop {
            match tunnel.decapsulate(Some(from.ip()), input, &mut out) {
                TunnResult::WriteToNetwork(bytes) => {
                    wireguard = Some(from);
                    let _ = socket.send_to(bytes, from);
                    // An empty datagram asks for what still waits to go out.
                    input = &[];
                    continue;
                }
                TunnResult::WriteToTunnelV4(packet, _) => {
                    wireguard = Some(from);
                    if reflect(packet)
                        && let TunnResult::WriteToNetwork(bytes) =
                            tunnel.encapsulate(packet, &mut sealed)
                    {
                        let _ = socket.send_to(bytes, from);
                    }
                }
                _ => {}
            }
            break;
        }
    }
}

/// Swaps source and destination. The checksums stay correct. False for a
/// packet that is not from `DEVICE` to `PEER`.
fn reflect(packet: &mut [u8]) -> bool {
    if packet.len() < 20 || packet[12..16] != DEVICE.octets() || packet[16..20] != PEER.octets() {
        return false;
    }
    packet[12..16].copy_from_slice(&PEER.octets());
    packet[16..20].copy_from_slice(&DEVICE.octets());
    true
}
