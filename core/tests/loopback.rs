use std::io::ErrorKind;
use std::net::{IpAddr, Ipv4Addr, Ipv6Addr, SocketAddr, SocketAddrV4, UdpSocket};
use std::path::PathBuf;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Mutex, MutexGuard, OnceLock};
use std::time::{Duration, Instant};

use base64::Engine as _;
use base64::engine::general_purpose::STANDARD;
use boringtun::noise::{Tunn, TunnResult};
use boringtun::x25519::{PublicKey, StaticSecret};

const PHONE_IP: [u8; 4] = [10, 7, 0, 0];
const PEER_IP: [u8; 4] = [10, 7, 0, 1];

static NEXT_TEMP_ID: AtomicU64 = AtomicU64::new(1);
static NEXT_TUNN_INDEX: AtomicU64 = AtomicU64::new(1);
static SHARED_LOOPBACK: OnceLock<SharedLoopback> = OnceLock::new();
static NETWORK_LOCK: Mutex<()> = Mutex::new(());

struct SharedLoopback {
    key_path: PathBuf,
    config_text: String,
    parsed: ParsedConfig,
}

#[derive(Clone, Debug)]
struct ParsedConfig {
    private_key_b64: String,
    private_key: [u8; 32],
    public_key_b64: String,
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
            "ghostcore_loopback_{label}_{}_{}",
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

fn lock_network() -> MutexGuard<'static, ()> {
    NETWORK_LOCK
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner())
}

fn shared_loopback() -> &'static SharedLoopback {
    SHARED_LOOPBACK.get_or_init(|| {
        let id = NEXT_TEMP_ID.fetch_add(1, Ordering::Relaxed);
        let dir = std::env::temp_dir().join(format!(
            "ghostcore_loopback_shared_{}_{}",
            std::process::id(),
            id
        ));
        std::fs::create_dir_all(&dir).expect("failed to create shared loopback dir");
        let key_path = dir.join("loopback.key");

        let cfg_before = ghostcore::loopback::config(&key_path)
            .expect("initial loopback::config must succeed");
        ghostcore::loopback::start(&key_path).expect("initial loopback::start must succeed");
        let cfg_after = ghostcore::loopback::config(&key_path)
            .expect("loopback::config after start must succeed");

        assert_eq!(
            cfg_before, cfg_after,
            "L3: config text must stay identical after start"
        );
        let parsed = parse_wg_config(&cfg_after);

        SharedLoopback {
            key_path,
            config_text: cfg_after,
            parsed,
        }
    })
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
        private_key_b64,
        private_key,
        public_key_b64,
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

    fn local_port(&self) -> u16 {
        self.socket
            .local_addr()
            .expect("client local_addr failed")
            .port()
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
fn l1_valid_ipv4_packets_echo_with_swapped_addresses() {
    let _guard = lock_network();
    let lb = shared_loopback();
    let mut client = WgClient::new(&lb.parsed);
    let mut rng = Xorshift64::new(0x11A2_33B4_55C6_77D8);

    let boundary_sizes: [usize; 16] = [
        20, 21, 22, 28, 39, 40, 60, 64, 128, 256, 512, 576, 1024, 1280, 1399, 1400,
    ];
    let mut sizes = Vec::with_capacity(320);
    sizes.extend_from_slice(&boundary_sizes);
    for _ in 0..304 {
        sizes.push(rng.range_usize(20, 1400));
    }
    assert!(sizes.len() >= 300);

    for (i, &size) in sizes.iter().enumerate() {
        let packet = make_ipv4_packet(&mut rng, PHONE_IP, PEER_IP, size);
        let expected = swap_ipv4_addrs(&packet);
        let reply = client.exchange_valid(&packet, Duration::from_secs(2));

        assert_eq!(
            reply.len(),
            packet.len(),
            "L1 packet {i}: reply length mismatch (sent {size}, got {})",
            reply.len()
        );
        assert_eq!(
            reply, expected,
            "L1 packet {i} (len {size}): reply must match packet with src/dst swapped"
        );

        if i == 0 {
            client.assert_no_packet(Duration::from_millis(60));
        }
    }

    client.assert_no_packet(Duration::from_millis(80));
}

#[test]
fn l2_non_matching_addresses_are_dropped_and_tunnel_continues() {
    let _guard = lock_network();
    let lb = shared_loopback();
    let mut client = WgClient::new(&lb.parsed);
    let mut rng = Xorshift64::new(0x22B3_44C5_66D7_88E9);

    let warmup = make_ipv4_packet(&mut rng, PHONE_IP, PEER_IP, 64);
    assert_eq!(
        client.exchange_valid(&warmup, Duration::from_secs(2)),
        swap_ipv4_addrs(&warmup)
    );

    let explicit_bad_pairs: [([u8; 4], [u8; 4]); 11] = [
        (PEER_IP, PHONE_IP),
        (PHONE_IP, PHONE_IP),
        (PEER_IP, PEER_IP),
        (PHONE_IP, [10, 7, 0, 2]),
        (PHONE_IP, [127, 0, 0, 1]),
        (PHONE_IP, [255, 255, 255, 255]),
        (PHONE_IP, [224, 0, 0, 1]),
        ([10, 7, 0, 2], PEER_IP),
        ([127, 0, 0, 1], PEER_IP),
        ([0, 0, 0, 0], PEER_IP),
        ([192, 168, 1, 10], [8, 8, 8, 8]),
    ];

    for (idx, &(src, dst)) in explicit_bad_pairs.iter().enumerate() {
        let len = rng.range_usize(20, 1400);
        let bad = make_ipv4_packet(&mut rng, src, dst, len);
        client.send_ipv4(&bad);
        client.assert_no_packet(Duration::from_millis(45));

        let check_len = rng.range_usize(20, 1400);
        let check = make_ipv4_packet(&mut rng, PHONE_IP, PEER_IP, check_len);
        let reply = client.exchange_valid(&check, Duration::from_secs(2));
        assert_eq!(
            reply,
            swap_ipv4_addrs(&check),
            "L2: tunnel must keep working after bad pair #{idx} ({src:?} -> {dst:?})"
        );
    }

    for batch in 0..10 {
        for j in 0..10 {
            let (src, dst) = loop {
                let candidate = match (batch + j) % 4 {
                    0 => (
                        PHONE_IP,
                        [rng.next_u8(), rng.next_u8(), rng.next_u8(), rng.next_u8()],
                    ),
                    1 => (
                        [rng.next_u8(), rng.next_u8(), rng.next_u8(), rng.next_u8()],
                        PEER_IP,
                    ),
                    2 => (PEER_IP, PHONE_IP),
                    _ => (
                        [rng.next_u8(), rng.next_u8(), rng.next_u8(), rng.next_u8()],
                        [rng.next_u8(), rng.next_u8(), rng.next_u8(), rng.next_u8()],
                    ),
                };
                if candidate != (PHONE_IP, PEER_IP) {
                    break candidate;
                }
            };
            let len = rng.range_usize(20, 1400);
            let bad = make_ipv4_packet(&mut rng, src, dst, len);
            client.send_ipv4(&bad);
        }

        let sentinel_len = rng.range_usize(40, 1400);
        let sentinel = make_ipv4_packet(&mut rng, PHONE_IP, PEER_IP, sentinel_len);
        let reply = client.exchange_valid(&sentinel, Duration::from_secs(2));
        assert_eq!(
            reply,
            swap_ipv4_addrs(&sentinel),
            "L2 batch {batch}: only the valid sentinel packet may be answered"
        );
        client.assert_no_packet(Duration::from_millis(45));
    }
}

#[test]
fn l3_config_key_persistence_uniqueness_creation_and_repair() {
    let dir = TempDir::new("l3");

    let key_a = dir.join("key_a");
    assert!(!key_a.exists());
    let cfg_a1 = ghostcore::loopback::config(&key_a).expect("config must create missing key file");
    assert!(key_a.exists(), "L3: missing key file must be created");
    let cfg_a2 = ghostcore::loopback::config(&key_a).expect("second config call must succeed");
    assert_eq!(
        cfg_a1, cfg_a2,
        "L3: config with the same key file must return identical text"
    );
    let parsed_a = parse_wg_config(&cfg_a1);

    let key_b = dir.join("key_b");
    let cfg_b = ghostcore::loopback::config(&key_b).expect("config for second key must succeed");
    let parsed_b = parse_wg_config(&cfg_b);
    assert_ne!(
        parsed_a.private_key_b64, parsed_b.private_key_b64,
        "L3: different key files must produce different PrivateKeys"
    );
    assert_ne!(
        parsed_a.public_key_b64, parsed_b.public_key_b64,
        "L3: different key files must produce different PublicKeys"
    );

    let damaged_cases: [(&str, Vec<u8>); 3] = [
        ("damaged_empty", Vec::new()),
        ("damaged_short", b"short".to_vec()),
        ("damaged_long", vec![0xFF; 4096]),
    ];
    for (name, bad_bytes) in damaged_cases {
        let damaged_path = dir.join(name);
        std::fs::write(&damaged_path, &bad_bytes).expect("failed to write damaged key file");

        let cfg_repaired = ghostcore::loopback::config(&damaged_path)
            .unwrap_or_else(|e| panic!("L3: config must replace damaged file {name}: {e:?}"));
        let parsed = parse_wg_config(&cfg_repaired);

        let _tunn = Tunn::new(
            StaticSecret::from(parsed.private_key),
            PublicKey::from(parsed.public_key),
            None,
            None,
            99,
            None,
        );

        let on_disk = std::fs::read(&damaged_path).expect("repaired key file must be readable");
        assert_ne!(
            on_disk, bad_bytes,
            "L3: damaged key file {name} must be replaced on disk"
        );
        assert!(
            !on_disk.is_empty(),
            "L3: repaired key file {name} must not be empty"
        );

        let cfg_again = ghostcore::loopback::config(&damaged_path)
            .expect("config after repair must succeed");
        assert_eq!(
            cfg_repaired, cfg_again,
            "L3: repaired key file {name} must produce stable config on subsequent calls"
        );
    }

    let lb = shared_loopback();
    let cfg_post_start =
        ghostcore::loopback::config(&lb.key_path).expect("config after start must succeed");
    assert_eq!(
        cfg_post_start, lb.config_text,
        "L3: config with the shared key file must stay identical after start"
    );
}

#[test]
fn l4_second_start_returns_ok_and_tunnel_keeps_working() {
    let _guard = lock_network();
    let lb = shared_loopback();
    let mut client = WgClient::new(&lb.parsed);
    let mut rng = Xorshift64::new(0x44D5_66E7_88F9_AA1B);

    let before = make_ipv4_packet(&mut rng, PHONE_IP, PEER_IP, 128);
    assert_eq!(
        client.exchange_valid(&before, Duration::from_secs(2)),
        swap_ipv4_addrs(&before)
    );

    ghostcore::loopback::start(&lb.key_path).expect("L4: second start must return Ok(())");
    ghostcore::loopback::start(&lb.key_path).expect("L4: third start must return Ok(())");

    let after = make_ipv4_packet(&mut rng, PHONE_IP, PEER_IP, 512);
    assert_eq!(
        client.exchange_valid(&after, Duration::from_secs(2)),
        swap_ipv4_addrs(&after),
        "L4: existing client must keep working after second start"
    );

    let mut fresh_client = WgClient::new(&lb.parsed);
    let fresh_pkt = make_ipv4_packet(&mut rng, PHONE_IP, PEER_IP, 256);
    assert_eq!(
        fresh_client.exchange_valid(&fresh_pkt, Duration::from_secs(2)),
        swap_ipv4_addrs(&fresh_pkt),
        "L4: fresh client must work after second start"
    );
}

#[test]
fn l5_stranger_random_udp_packets_do_not_disrupt_or_hijack_tunnel() {
    let _guard = lock_network();
    let lb = shared_loopback();
    let mut client = WgClient::new(&lb.parsed);
    let mut rng = Xorshift64::new(0x55E6_77F8_990A_BB2C);

    let first = make_ipv4_packet(&mut rng, PHONE_IP, PEER_IP, 96);
    assert_eq!(
        client.exchange_valid(&first, Duration::from_secs(2)),
        swap_ipv4_addrs(&first)
    );

    let stranger = UdpSocket::bind("127.0.0.1:0").expect("failed to bind stranger UDP socket");
    stranger
        .set_read_timeout(Some(Duration::from_millis(120)))
        .expect("failed to set stranger read timeout");
    let endpoint = SocketAddr::V4(lb.parsed.endpoint);

    for round in 0..8 {
        for _ in 0..6 {
            let len = rng.range_usize(1, 1400);
            let mut junk = vec![0u8; len];
            rng.fill_bytes(&mut junk);
            stranger
                .send_to(&junk, endpoint)
                .expect("stranger send_to failed");
        }

        for &(msg_type, len) in &[(1u8, 148usize), (2u8, 92usize), (4u8, 64usize)] {
            let mut fake_wg = vec![0u8; len];
            rng.fill_bytes(&mut fake_wg);
            fake_wg[0] = msg_type;
            fake_wg[1] = 0;
            fake_wg[2] = 0;
            fake_wg[3] = 0;
            stranger
                .send_to(&fake_wg, endpoint)
                .expect("stranger fake WG send_to failed");
        }

        let len = rng.range_usize(20, 1400);
        let pkt = make_ipv4_packet(&mut rng, PHONE_IP, PEER_IP, len);
        let reply = client.exchange_valid(&pkt, Duration::from_secs(2));
        assert_eq!(
            reply,
            swap_ipv4_addrs(&pkt),
            "L5 round {round}: legitimate client must continue receiving exact replies"
        );
    }

    let mut stray_buf = [0u8; 4096];
    match stranger.recv_from(&mut stray_buf) {
        Err(e) if e.kind() == ErrorKind::WouldBlock || e.kind() == ErrorKind::TimedOut => {}
        Ok((n, from)) => {
            panic!("L5: stranger received unexpected {n} bytes from {from}");
        }
        Err(e) => panic!("stranger recv_from returned unexpected error: {e}"),
    }
}

#[test]
fn l6_reconnect_from_new_udp_port_routes_answers_to_new_port() {
    let _guard = lock_network();
    let lb = shared_loopback();
    let mut rng = Xorshift64::new(0x66F7_8809_AA1B_CC3D);

    let mut client1 = WgClient::new(&lb.parsed);
    let port1 = client1.local_port();
    for _ in 0..5 {
        let len = rng.range_usize(20, 1400);
        let pkt = make_ipv4_packet(&mut rng, PHONE_IP, PEER_IP, len);
        assert_eq!(
            client1.exchange_valid(&pkt, Duration::from_secs(2)),
            swap_ipv4_addrs(&pkt)
        );
    }

    let mut client2 = WgClient::new(&lb.parsed);
    let port2 = client2.local_port();
    assert_ne!(
        port1, port2,
        "L6: reconnected client must use a new UDP port"
    );

    for i in 0..10 {
        let len = rng.range_usize(20, 1400);
        let pkt = make_ipv4_packet(&mut rng, PHONE_IP, PEER_IP, len);
        let reply = client2.exchange_valid(&pkt, Duration::from_secs(2));
        assert_eq!(
            reply,
            swap_ipv4_addrs(&pkt),
            "L6 reconnect #1 packet {i}: answer must return to new port {port2}"
        );
    }
    client1.assert_no_packet(Duration::from_millis(80));

    let mut client3 = WgClient::new(&lb.parsed);
    let port3 = client3.local_port();
    assert_ne!(port3, port1);
    assert_ne!(port3, port2);

    for i in 0..5 {
        let len = rng.range_usize(20, 1400);
        let pkt = make_ipv4_packet(&mut rng, PHONE_IP, PEER_IP, len);
        let reply = client3.exchange_valid(&pkt, Duration::from_secs(2));
        assert_eq!(
            reply,
            swap_ipv4_addrs(&pkt),
            "L6 reconnect #2 packet {i}: answer must return to new port {port3}"
        );
    }
    client2.assert_no_packet(Duration::from_millis(80));
}

fn discover_non_localhost_v4_candidates() -> Vec<Ipv4Addr> {
    let mut out = Vec::new();
    let probe_targets = ["192.0.2.1:80", "198.51.100.1:80", "10.255.255.1:80"];
    for target in probe_targets {
        if let Ok(sock) = UdpSocket::bind("0.0.0.0:0") {
            if sock.connect(target).is_ok() {
                if let Ok(SocketAddr::V4(v4)) = sock.local_addr() {
                    let ip = *v4.ip();
                    if ip != Ipv4Addr::LOCALHOST && !ip.is_unspecified() && !out.contains(&ip) {
                        out.push(ip);
                    }
                }
            }
        }
    }
    let alt_loopback = Ipv4Addr::new(127, 0, 0, 2);
    if !out.contains(&alt_loopback) {
        out.push(alt_loopback);
    }
    out
}

fn build_handshake_init(cfg: &ParsedConfig) -> Vec<u8> {
    let mut tunn = Tunn::new(
        StaticSecret::from(cfg.private_key),
        PublicKey::from(cfg.public_key),
        None,
        None,
        NEXT_TUNN_INDEX.fetch_add(1, Ordering::Relaxed) as u32,
        None,
    );
    let mut rng = Xorshift64::new(0x7708_991A_BB2C_DD4E);
    let pkt = make_ipv4_packet(&mut rng, PHONE_IP, PEER_IP, 40);
    let mut dst = [0u8; 4096];
    match tunn.encapsulate(&pkt, &mut dst) {
        TunnResult::WriteToNetwork(out) => out.to_vec(),
        TunnResult::Err(err) => {
            panic!("expected handshake initiation datagram, got Err({err:?})")
        }
        TunnResult::Done => panic!("expected handshake initiation datagram, got Done"),
        TunnResult::WriteToTunnelV4(_, _) => {
            panic!("expected handshake initiation datagram, got WriteToTunnelV4")
        }
        TunnResult::WriteToTunnelV6(_, _) => {
            panic!("expected handshake initiation datagram, got WriteToTunnelV6")
        }
    }
}

#[test]
fn l7_endpoint_listens_on_127_0_0_1_only() {
    let _guard = lock_network();
    let lb = shared_loopback();
    let port = lb.parsed.endpoint.port();

    assert_eq!(
        *lb.parsed.endpoint.ip(),
        Ipv4Addr::LOCALHOST,
        "L7: config Endpoint must be 127.0.0.1"
    );
    assert_ne!(port, 0);

    let handshake = build_handshake_init(&lb.parsed);

    for alt_ip in discover_non_localhost_v4_candidates() {
        if UdpSocket::bind((alt_ip, 0)).is_err() {
            continue;
        }

        let probe = UdpSocket::bind("0.0.0.0:0").expect("failed to bind IPv4 probe socket");
        probe
            .set_read_timeout(Some(Duration::from_millis(120)))
            .expect("failed to set probe timeout");
        let target = SocketAddr::new(IpAddr::V4(alt_ip), port);
        if probe.send_to(&handshake, target).is_ok() {
            let mut buf = [0u8; 4096];
            match probe.recv_from(&mut buf) {
                Ok((n, from)) => {
                    panic!(
                        "L7: endpoint answered WireGuard handshake on non-127.0.0.1 address {alt_ip}:{port} ({n} bytes from {from})"
                    );
                }
                Err(e)
                    if e.kind() == ErrorKind::WouldBlock
                        || e.kind() == ErrorKind::TimedOut
                        || e.kind() == ErrorKind::ConnectionRefused => {}
                Err(e) => panic!("unexpected probe error on {alt_ip}:{port}: {e}"),
            }
        }

        let bind_check = UdpSocket::bind((alt_ip, port));
        assert!(
            bind_check.is_ok(),
            "L7: binding ({alt_ip}, {port}) failed ({:?}), indicating endpoint may be bound to 0.0.0.0 instead of 127.0.0.1",
            bind_check.err()
        );
    }

    if let Ok(v6_probe) = UdpSocket::bind((Ipv6Addr::LOCALHOST, 0)) {
        v6_probe
            .set_read_timeout(Some(Duration::from_millis(120)))
            .expect("failed to set IPv6 probe timeout");
        let v6_target = SocketAddr::new(IpAddr::V6(Ipv6Addr::LOCALHOST), port);
        if v6_probe.send_to(&handshake, v6_target).is_ok() {
            let mut buf = [0u8; 4096];
            match v6_probe.recv_from(&mut buf) {
                Ok((n, from)) => {
                    panic!(
                        "L7: endpoint answered WireGuard handshake on IPv6 [::1]:{port} ({n} bytes from {from})"
                    );
                }
                Err(e)
                    if e.kind() == ErrorKind::WouldBlock
                        || e.kind() == ErrorKind::TimedOut
                        || e.kind() == ErrorKind::ConnectionRefused => {}
                Err(e) => panic!("unexpected IPv6 probe error: {e}"),
            }
        }
    }
}

#[test]
fn l8_config_in_missing_folder_fails_with_loopback_code() {
    let id = NEXT_TEMP_ID.fetch_add(1, Ordering::Relaxed);
    let missing_dir = std::env::temp_dir().join(format!(
        "ghostcore_missing_folder_{}_{}",
        std::process::id(),
        id
    ));
    let nested_key = missing_dir.join("nested").join("keys.bin");
    assert!(
        !missing_dir.exists(),
        "precondition: test folder must not exist"
    );

    let err = ghostcore::loopback::config(&nested_key)
        .expect_err("L8: config on a path inside a missing folder must fail");
    assert_eq!(
        err.code, "loopback",
        "L8: Failure.code must be \"loopback\", got {:?}",
        err
    );
    assert!(
        !err.message.is_empty(),
        "L8: Failure.message should describe the error"
    );
    assert_eq!(err, err, "Failure must implement PartialEq");
    assert!(!format!("{err:?}").is_empty(), "Failure must implement Debug");
}
