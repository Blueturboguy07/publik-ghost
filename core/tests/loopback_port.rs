use std::io::ErrorKind;
use std::net::{Ipv4Addr, SocketAddr, SocketAddrV4, UdpSocket};
use std::path::PathBuf;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::mpsc;
use std::time::{Duration, Instant};

use base64::Engine as _;
use base64::engine::general_purpose::STANDARD;
use boringtun::noise::{Tunn, TunnResult};
use boringtun::x25519::{PublicKey, StaticSecret};

const LOOPBACK_PORT: u16 = 51987;
const PHONE_IP: [u8; 4] = [10, 7, 0, 0];
const PEER_IP: [u8; 4] = [10, 7, 0, 1];
const BLOCKED_START_LIMIT: Duration = Duration::from_secs(5);

static NEXT_TEMP_ID: AtomicU64 = AtomicU64::new(1);
static NEXT_TUNN_INDEX: AtomicU64 = AtomicU64::new(1);

#[derive(Clone, Debug)]
struct ParsedConfig {
    private_key: [u8; 32],
    public_key: [u8; 32],
    endpoint: SocketAddrV4,
}

struct TempDir {
    path: PathBuf,
}

impl TempDir {
    fn new(label: &str) -> Self {
        let id = NEXT_TEMP_ID.fetch_add(1, Ordering::Relaxed);
        let path = std::env::temp_dir().join(format!(
            "ghostcore_loopback_port_{label}_{}_{}",
            std::process::id(),
            id
        ));
        std::fs::create_dir_all(&path).expect("failed to create temp directory");
        Self { path }
    }

    fn join(&self, name: &str) -> PathBuf {
        self.path.join(name)
    }
}

impl Drop for TempDir {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.path);
    }
}

struct Xorshift64(u64);

impl Xorshift64 {
    fn new(seed: u64) -> Self {
        assert_ne!(seed, 0, "xorshift seed must be non-zero");
        Self(seed)
    }

    fn next_u64(&mut self) -> u64 {
        let mut x = self.0;
        x ^= x << 13;
        x ^= x >> 7;
        x ^= x << 17;
        self.0 = x;
        x
    }

    fn next_u8(&mut self) -> u8 {
        self.next_u64() as u8
    }

    fn next_u16(&mut self) -> u16 {
        self.next_u64() as u16
    }

    fn range_usize(&mut self, low: usize, high_inclusive: usize) -> usize {
        let span = (high_inclusive - low + 1) as u64;
        low + (self.next_u64() % span) as usize
    }

    fn fill_bytes(&mut self, buf: &mut [u8]) {
        for byte in buf.iter_mut() {
            *byte = self.next_u8();
        }
    }
}

fn decode_key_32(value: &str, field: &str) -> [u8; 32] {
    let raw = STANDARD
        .decode(value.trim())
        .unwrap_or_else(|e| panic!("{field} is not valid standard base64 ({value:?}): {e}"));
    assert_eq!(
        raw.len(),
        32,
        "{field} must decode to 32 bytes, got {}",
        raw.len()
    );
    raw.try_into().expect("32-byte key")
}

fn parse_wg_config(text: &str) -> ParsedConfig {
    let mut section: Option<&str> = None;
    let mut private_key_b64: Option<String> = None;
    let mut address: Option<String> = None;
    let mut public_key_b64: Option<String> = None;
    let mut allowed_ips: Option<String> = None;
    let mut endpoint_str: Option<String> = None;

    for raw_line in text.lines() {
        let line = raw_line.trim();
        if line.is_empty() || line.starts_with('#') || line.starts_with(';') {
            continue;
        }
        if line.starts_with('[') && line.ends_with(']') {
            section = Some(line[1..line.len() - 1].trim());
            continue;
        }
        let Some((key, value)) = line.split_once('=') else {
            panic!("malformed WireGuard config line: {line:?}");
        };
        let key = key.trim();
        let value = value.trim().to_string();
        match (section, key) {
            (Some("Interface"), "PrivateKey") => private_key_b64 = Some(value),
            (Some("Interface"), "Address") => address = Some(value),
            (Some("Peer"), "PublicKey") => public_key_b64 = Some(value),
            (Some("Peer"), "AllowedIPs") => allowed_ips = Some(value),
            (Some("Peer"), "Endpoint") => endpoint_str = Some(value),
            _ => {}
        }
    }

    let private_key_b64 = private_key_b64.expect("missing [Interface] PrivateKey");
    let address = address.expect("missing [Interface] Address");
    let public_key_b64 = public_key_b64.expect("missing [Peer] PublicKey");
    let allowed_ips = allowed_ips.expect("missing [Peer] AllowedIPs");
    let endpoint_str = endpoint_str.expect("missing [Peer] Endpoint");

    assert_eq!(address, "10.7.0.0/32", "phone Address must be 10.7.0.0/32");
    assert_eq!(
        allowed_ips, "10.7.0.1/32",
        "peer AllowedIPs must be 10.7.0.1/32"
    );

    let endpoint_addr: SocketAddr = endpoint_str
        .parse()
        .unwrap_or_else(|e| panic!("invalid Endpoint {endpoint_str:?}: {e}"));
    let endpoint = match endpoint_addr {
        SocketAddr::V4(v4) => v4,
        SocketAddr::V6(v6) => panic!("Endpoint must be IPv4 127.0.0.1, got IPv6 {v6}"),
    };
    assert_eq!(
        *endpoint.ip(),
        Ipv4Addr::LOCALHOST,
        "Endpoint must be on 127.0.0.1"
    );
    assert_ne!(endpoint.port(), 0, "Endpoint port must be non-zero");

    let private_key = decode_key_32(&private_key_b64, "PrivateKey");
    let public_key = decode_key_32(&public_key_b64, "PublicKey");

    let own_pub = PublicKey::from(&StaticSecret::from(private_key));
    let peer_pub = PublicKey::from(public_key);
    assert_ne!(
        own_pub.as_bytes(),
        peer_pub.as_bytes(),
        "client and peer must have distinct keypairs"
    );

    ParsedConfig {
        private_key,
        public_key,
        endpoint,
    }
}

fn ipv4_checksum(header: &[u8]) -> u16 {
    let mut sum: u32 = 0;
    let mut i = 0;
    while i + 1 < header.len() {
        sum += u16::from_be_bytes([header[i], header[i + 1]]) as u32;
        i += 2;
    }
    if i < header.len() {
        sum += (header[i] as u32) << 8;
    }
    while (sum >> 16) != 0 {
        sum = (sum & 0xFFFF) + (sum >> 16);
    }
    !(sum as u16)
}

fn make_ipv4_packet(rng: &mut Xorshift64, src: [u8; 4], dst: [u8; 4], total_len: usize) -> Vec<u8> {
    assert!((20..=1400).contains(&total_len));
    let mut pkt = vec![0u8; total_len];
    pkt[0] = 0x45;
    pkt[1] = rng.next_u8();
    let len_bytes = (total_len as u16).to_be_bytes();
    pkt[2] = len_bytes[0];
    pkt[3] = len_bytes[1];
    let id_bytes = rng.next_u16().to_be_bytes();
    pkt[4] = id_bytes[0];
    pkt[5] = id_bytes[1];
    pkt[6] = if rng.next_u8() & 1 == 0 { 0x40 } else { 0x00 };
    pkt[7] = 0x00;
    pkt[8] = (rng.next_u8() % 200) + 32;
    pkt[9] = match rng.next_u8() % 4 {
        0 => 6,
        1 => 17,
        2 => 1,
        _ => rng.next_u8(),
    };
    pkt[10] = 0;
    pkt[11] = 0;
    pkt[12..16].copy_from_slice(&src);
    pkt[16..20].copy_from_slice(&dst);

    let csum = ipv4_checksum(&pkt[..20]).to_be_bytes();
    pkt[10] = csum[0];
    pkt[11] = csum[1];
    debug_assert_eq!(ipv4_checksum(&pkt[..20]), 0);

    rng.fill_bytes(&mut pkt[20..]);
    pkt
}

fn swap_ipv4_addrs(pkt: &[u8]) -> Vec<u8> {
    assert!(pkt.len() >= 20);
    let mut out = pkt.to_vec();
    out[12..16].copy_from_slice(&pkt[16..20]);
    out[16..20].copy_from_slice(&pkt[12..16]);
    out
}

struct WgClient {
    tunn: Tunn,
    socket: UdpSocket,
    endpoint: SocketAddr,
}

impl WgClient {
    fn new(cfg: &ParsedConfig) -> Self {
        std::thread::sleep(Duration::from_millis(2));
        let index = NEXT_TUNN_INDEX.fetch_add(1, Ordering::Relaxed) as u32;
        let tunn = Tunn::new(
            StaticSecret::from(cfg.private_key),
            PublicKey::from(cfg.public_key),
            None,
            None,
            index,
            None,
        );
        let socket = UdpSocket::bind("127.0.0.1:0").expect("failed to bind client UDP socket");
        Self {
            tunn,
            socket,
            endpoint: SocketAddr::V4(cfg.endpoint),
        }
    }

    fn send_ipv4(&mut self, packet: &[u8]) {
        let mut dst = [0u8; 4096];
        match self.tunn.encapsulate(packet, &mut dst) {
            TunnResult::WriteToNetwork(out) => {
                self.socket
                    .send_to(out, self.endpoint)
                    .expect("failed to send WireGuard datagram");
            }
            TunnResult::Done => {}
            TunnResult::Err(err) => {
                panic!("boringtun encapsulate returned error: {err:?}");
            }
            TunnResult::WriteToTunnelV4(_, _) | TunnResult::WriteToTunnelV6(_, _) => {
                panic!("boringtun encapsulate returned unexpected tunnel write");
            }
        }
    }

    fn recv_ipv4(&mut self, timeout: Duration) -> Option<Vec<u8>> {
        let deadline = Instant::now() + timeout;
        let mut recv_buf = [0u8; 4096];
        let mut dec_buf = [0u8; 4096];

        loop {
            let remaining = deadline.saturating_duration_since(Instant::now());
            if remaining.is_zero() {
                return None;
            }
            self.socket
                .set_read_timeout(Some(remaining.max(Duration::from_millis(1))))
                .expect("failed to set read timeout");

            let (n, from) = match self.socket.recv_from(&mut recv_buf) {
                Ok(pair) => pair,
                Err(e)
                    if e.kind() == ErrorKind::WouldBlock || e.kind() == ErrorKind::TimedOut =>
                {
                    return None;
                }
                Err(e) if e.kind() == ErrorKind::Interrupted => continue,
                Err(e) => panic!("client recv_from failed: {e}"),
            };

            assert_eq!(
                from, self.endpoint,
                "received UDP packet from unexpected peer {from}, expected {}",
                self.endpoint
            );

            let mut input: &[u8] = &recv_buf[..n];
            loop {
                match self.tunn.decapsulate(None, input, &mut dec_buf) {
                    TunnResult::WriteToNetwork(out) => {
                        self.socket
                            .send_to(out, self.endpoint)
                            .expect("failed to send follow-up WireGuard datagram");
                        input = &[];
                    }
                    TunnResult::WriteToTunnelV4(pkt, _src) => {
                        return Some(pkt.to_vec());
                    }
                    TunnResult::WriteToTunnelV6(_, _) => {
                        panic!("received unexpected IPv6 packet from IPv4 loopback");
                    }
                    TunnResult::Done => break,
                    TunnResult::Err(err) => {
                        panic!("boringtun decapsulate returned error: {err:?}");
                    }
                }
            }
        }
    }

    fn exchange_valid(&mut self, packet: &[u8], timeout: Duration) -> Vec<u8> {
        self.send_ipv4(packet);
        self.recv_ipv4(timeout)
            .expect("expected echoed IPv4 packet from loopback, timed out")
    }

    fn assert_no_packet(&mut self, wait: Duration) {
        if let Some(pkt) = self.recv_ipv4(wait) {
            panic!(
                "expected no packet within {wait:?}, but received {} bytes",
                pkt.len()
            );
        }
    }
}

#[test]
fn l11_port_conflict_returns_loopback_error_and_recovers_after_release() {
    let dir = TempDir::new("l11");
    let key_path = dir.join("loopback.key");
    let bind_addr = SocketAddrV4::new(Ipv4Addr::LOCALHOST, LOOPBACK_PORT);

    let blocker = UdpSocket::bind(bind_addr).unwrap_or_else(|e| {
        panic!("L11 setup: failed to hold UDP {bind_addr} before loopback::start: {e}")
    });
    assert_eq!(
        blocker.local_addr().expect("blocker local_addr failed"),
        SocketAddr::V4(bind_addr)
    );

    let cfg_before = ghostcore::loopback::config(&key_path)
        .expect("L11: loopback::config must succeed while UDP 127.0.0.1:51987 is held");
    let parsed_before = parse_wg_config(&cfg_before);
    assert_eq!(
        parsed_before.endpoint, bind_addr,
        "L11: config endpoint must be {bind_addr}"
    );

    let key_path_blocked = key_path.clone();
    let (tx, rx) = mpsc::channel();
    let started = Instant::now();
    let handle = std::thread::spawn(move || {
        let res = ghostcore::loopback::start(&key_path_blocked);
        let elapsed = started.elapsed();
        let outcome = match res {
            Ok(()) => Ok(()),
            Err(err) => {
                assert_eq!(err, err, "Failure must implement PartialEq");
                let debug_repr = format!("{err:?}");
                Err((err.code, err.message, debug_repr))
            }
        };
        let _ = tx.send((outcome, elapsed));
    });

    let (blocked_result, elapsed) = match rx.recv_timeout(Duration::from_millis(5500)) {
        Ok(pair) => pair,
        Err(mpsc::RecvTimeoutError::Timeout) => {
            panic!(
                "L11: loopback::start did not return within 5 seconds while UDP {bind_addr} was held"
            );
        }
        Err(mpsc::RecvTimeoutError::Disconnected) => {
            panic!("L11: loopback::start panicked while UDP {bind_addr} was held");
        }
    };
    handle
        .join()
        .expect("L11: thread running loopback::start panicked");

    assert!(
        elapsed < BLOCKED_START_LIMIT,
        "L11: loopback::start took {elapsed:?} while UDP {bind_addr} was held, must be less than {BLOCKED_START_LIMIT:?}"
    );
    let (err_code, err_message, err_debug) = blocked_result.expect_err(
        "L11: loopback::start must return Err when UDP 127.0.0.1:51987 is already held",
    );
    assert_eq!(
        err_code, "loopback",
        "L11: Failure.code must be \"loopback\", got {err_debug}"
    );
    assert!(
        !err_message.is_empty(),
        "L11: Failure.message must not be empty"
    );
    assert!(!err_debug.is_empty(), "Failure must implement Debug");

    drop(blocker);

    ghostcore::loopback::start(&key_path).unwrap_or_else(|e| {
        panic!(
            "L11: next loopback::start after releasing UDP {bind_addr} must return Ok, got {e:?}"
        )
    });

    let cfg_after = ghostcore::loopback::config(&key_path)
        .expect("L11: loopback::config after recovery start must succeed");
    assert_eq!(
        cfg_after, cfg_before,
        "L11: config for the same keys must stay identical after recovery start"
    );
    let parsed = parse_wg_config(&cfg_after);
    assert_eq!(
        parsed.endpoint, bind_addr,
        "L11: parsed config endpoint must be {bind_addr}"
    );

    let mut client = WgClient::new(&parsed);
    let mut rng = Xorshift64::new(0xB1C2_D3E4_F506_1728);

    let fixed_sizes: [usize; 6] = [20, 40, 64, 512, 1280, 1400];
    let mut sizes = Vec::with_capacity(20);
    sizes.extend_from_slice(&fixed_sizes);
    for _ in 0..14 {
        sizes.push(rng.range_usize(20, 1400));
    }

    for (i, &size) in sizes.iter().enumerate() {
        let packet = make_ipv4_packet(&mut rng, PHONE_IP, PEER_IP, size);
        let expected = swap_ipv4_addrs(&packet);
        let reply = client.exchange_valid(&packet, Duration::from_secs(2));
        assert_eq!(
            reply.len(),
            packet.len(),
            "L11 packet {i}: reply length mismatch (sent {size}, got {})",
            reply.len()
        );
        assert_eq!(
            reply, expected,
            "L11 packet {i} (len {size}): reply must match packet with addresses swapped"
        );
    }

    client.assert_no_packet(Duration::from_millis(60));
}
