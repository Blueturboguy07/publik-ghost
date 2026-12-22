use std::io::ErrorKind;
use std::net::{Ipv4Addr, SocketAddr, SocketAddrV4, UdpSocket};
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
static SHARED_LOOPBACK: OnceLock<ParsedConfig> = OnceLock::new();
static NETWORK_LOCK: Mutex<()> = Mutex::new(());

#[derive(Clone, Debug)]
struct ParsedConfig {
    private_key: [u8; 32],
    public_key: [u8; 32],
    endpoint: SocketAddrV4,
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

fn shared_config() -> &'static ParsedConfig {
    SHARED_LOOPBACK.get_or_init(|| {
        let id = NEXT_TEMP_ID.fetch_add(1, Ordering::Relaxed);
        let dir = std::env::temp_dir().join(format!(
            "ghostcore_loopback_long_shared_{}_{}",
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
            "config text must stay identical after start"
        );
        parse_wg_config(&cfg_after)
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
        let socket = UdpSocket::bind("127.0.0.1:0").expect("failed to bind client UDP socket");
        Self::with_socket(cfg, socket)
    }

    fn with_socket(cfg: &ParsedConfig, socket: UdpSocket) -> Self {
        std::thread::sleep(Duration::from_millis(5));
        let index = NEXT_TUNN_INDEX.fetch_add(1, Ordering::Relaxed) as u32;
        let tunn = Tunn::new(
            StaticSecret::from(cfg.private_key),
            PublicKey::from(cfg.public_key),
            None,
            None,
            index,
            None,
        );
        Self {
            tunn,
            socket,
            endpoint: SocketAddr::V4(cfg.endpoint),
        }
    }

    fn into_socket(self) -> UdpSocket {
        self.socket
    }

    fn local_port(&self) -> u16 {
        self.socket
            .local_addr()
            .expect("client local_addr failed")
            .port()
    }

    fn replace_socket(&mut self, new_socket: UdpSocket) -> UdpSocket {
        std::mem::replace(&mut self.socket, new_socket)
    }

    fn send_ipv4_expect_handshake(&mut self, packet: &[u8]) {
        let mut dst = [0u8; 4096];
        match self.tunn.encapsulate(packet, &mut dst) {
            TunnResult::WriteToNetwork(out) => {
                assert!(
                    out.starts_with(&[1, 0, 0, 0]),
                    "expected WireGuard handshake initiation (type 1), got {} bytes with header {:?}",
                    out.len(),
                    &out[..out.len().min(4)]
                );
                self.socket
                    .send_to(out, self.endpoint)
                    .expect("failed to send WireGuard handshake initiation");
            }
            TunnResult::Done => {
                panic!("expected handshake initiation datagram, got Done");
            }
            TunnResult::Err(err) => {
                panic!("boringtun encapsulate returned error: {err:?}");
            }
            TunnResult::WriteToTunnelV4(_, _) | TunnResult::WriteToTunnelV6(_, _) => {
                panic!("boringtun encapsulate returned unexpected tunnel write");
            }
        }
    }

    fn send_ipv4_transport_only(&mut self, packet: &[u8]) {
        let mut dst = [0u8; 4096];
        match self.tunn.encapsulate(packet, &mut dst) {
            TunnResult::WriteToNetwork(out) => {
                assert!(
                    out.len() >= 32 && out.starts_with(&[4, 0, 0, 0]),
                    "expected WireGuard transport data (type 4) with no new handshake, got {} bytes with header {:?}",
                    out.len(),
                    &out[..out.len().min(4)]
                );
                self.socket
                    .send_to(out, self.endpoint)
                    .expect("failed to send WireGuard transport datagram");
            }
            TunnResult::Done => {
                panic!("expected transport datagram, got Done");
            }
            TunnResult::Err(err) => {
                panic!("boringtun encapsulate returned error: {err:?}");
            }
            TunnResult::WriteToTunnelV4(_, _) | TunnResult::WriteToTunnelV6(_, _) => {
                panic!("boringtun encapsulate returned unexpected tunnel write");
            }
        }
    }

    fn recv_ipv4_until(&mut self, deadline: Instant, allow_handshake: bool) -> Option<Vec<u8>> {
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

            if !allow_handshake {
                assert!(
                    recv_buf[..n].starts_with(&[4, 0, 0, 0]),
                    "expected WireGuard transport data (type 4) without a new handshake, got {n} bytes with header {:?}",
                    &recv_buf[..n.min(4)]
                );
            }

            let mut input: &[u8] = &recv_buf[..n];
            loop {
                match self.tunn.decapsulate(None, input, &mut dec_buf) {
                    TunnResult::WriteToNetwork(out) => {
                        assert!(
                            allow_handshake,
                            "unexpected follow-up WireGuard network message during transport-only exchange"
                        );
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

    fn assert_no_packet(&mut self, wait: Duration) {
        if let Some(pkt) = self.recv_ipv4_until(Instant::now() + wait, true) {
            panic!(
                "expected no packet within {wait:?}, but received {} bytes",
                pkt.len()
            );
        }
    }
}

fn assert_socket_silent(socket: &UdpSocket, wait: Duration, context: &str) {
    let deadline = Instant::now() + wait;
    let mut buf = [0u8; 4096];

    loop {
        let remaining = deadline.saturating_duration_since(Instant::now());
        if remaining.is_zero() {
            return;
        }
        socket
            .set_read_timeout(Some(remaining.max(Duration::from_millis(1))))
            .expect("failed to set read timeout on old socket");
        match socket.recv_from(&mut buf) {
            Ok((n, from)) => {
                let port = socket.local_addr().map(|a| a.port()).unwrap_or(0);
                panic!(
                    "{context}: old port {port} must get nothing, but received {n} bytes from {from}"
                );
            }
            Err(e) if e.kind() == ErrorKind::WouldBlock || e.kind() == ErrorKind::TimedOut => {
                return;
            }
            Err(e) if e.kind() == ErrorKind::Interrupted => continue,
            Err(e) => panic!("{context}: recv_from on old socket failed: {e}"),
        }
    }
}

fn poll_any_old_socket(old_sockets: &[UdpSocket]) -> Option<(u16, usize, SocketAddr)> {
    let mut buf = [0u8; 4096];
    for sock in old_sockets.iter().rev() {
        sock.set_read_timeout(Some(Duration::from_millis(20)))
            .expect("failed to set diagnostic timeout on old socket");
        if let Ok((n, from)) = sock.recv_from(&mut buf) {
            let port = sock.local_addr().map(|a| a.port()).unwrap_or(0);
            return Some((port, n, from));
        }
    }
    None
}

#[test]
fn l9_session_roams_across_udp_ports_without_new_handshake() {
    let _guard = lock_network();
    let cfg = shared_config();
    let mut rng = Xorshift64::new(0x99A0_B1C2_D3E4_F506);

    let mut client = WgClient::new(cfg);
    let mut used_ports = vec![client.local_port()];
    let mut old_sockets: Vec<UdpSocket> = Vec::new();

    let init_pkt = make_ipv4_packet(&mut rng, PHONE_IP, PEER_IP, 128);
    client.send_ipv4_expect_handshake(&init_pkt);
    let init_reply = client
        .recv_ipv4_until(Instant::now() + Duration::from_secs(2), true)
        .expect("L9: initial handshake packet must be answered");
    assert_eq!(
        init_reply,
        swap_ipv4_addrs(&init_pkt),
        "L9: initial packet reply mismatch"
    );

    for i in 0..5 {
        let len = rng.range_usize(20, 1400);
        let pkt = make_ipv4_packet(&mut rng, PHONE_IP, PEER_IP, len);
        client.send_ipv4_transport_only(&pkt);
        let reply = client
            .recv_ipv4_until(Instant::now() + Duration::from_secs(2), false)
            .unwrap_or_else(|| {
                panic!("L9: pre-roam packet {i} on initial port timed out")
            });
        assert_eq!(
            reply,
            swap_ipv4_addrs(&pkt),
            "L9: pre-roam packet {i} reply mismatch"
        );
    }

    const PORT_CHANGES: usize = 6;
    const PACKETS_PER_PORT: usize = 12;
    let boundary_sizes: [usize; PORT_CHANGES] = [20, 21, 64, 512, 1280, 1400];

    for change_idx in 1..=PORT_CHANGES {
        let new_socket = UdpSocket::bind("127.0.0.1:0")
            .expect("failed to bind roamed client UDP socket");
        let new_port = new_socket
            .local_addr()
            .expect("roamed socket local_addr failed")
            .port();
        assert!(
            !used_ports.contains(&new_port),
            "L9: roamed port {new_port} must differ from previously used ports {used_ports:?}"
        );

        let previous_socket = client.replace_socket(new_socket);
        old_sockets.push(previous_socket);
        used_ports.push(new_port);

        for pkt_idx in 0..PACKETS_PER_PORT {
            let size = if pkt_idx == 0 {
                boundary_sizes[change_idx - 1]
            } else {
                rng.range_usize(20, 1400)
            };
            let pkt = make_ipv4_packet(&mut rng, PHONE_IP, PEER_IP, size);
            let expected = swap_ipv4_addrs(&pkt);

            client.send_ipv4_transport_only(&pkt);
            let reply = match client.recv_ipv4_until(Instant::now() + Duration::from_secs(2), false)
            {
                Some(reply) => reply,
                None => {
                    if let Some((old_port, leaked_len, from)) = poll_any_old_socket(&old_sockets) {
                        panic!(
                            "L9 port change {change_idx} packet {pkt_idx}: no reply on new port {new_port}; server sent {leaked_len} bytes from {from} to old port {old_port}"
                        );
                    }
                    panic!(
                        "L9 port change {change_idx} packet {pkt_idx} (len {size}): timed out waiting for reply on new port {new_port}"
                    );
                }
            };

            assert_eq!(
                reply.len(),
                pkt.len(),
                "L9 port change {change_idx} packet {pkt_idx}: reply length mismatch"
            );
            assert_eq!(
                reply, expected,
                "L9 port change {change_idx} packet {pkt_idx}: reply on new port {new_port} must match swapped packet"
            );
        }

        let last_idx = old_sockets.len() - 1;
        for (idx, old_sock) in old_sockets.iter().enumerate() {
            let wait = if idx == last_idx {
                Duration::from_millis(50)
            } else {
                Duration::from_millis(10)
            };
            let ctx = format!("L9 after port change {change_idx} (roamed to {new_port})");
            assert_socket_silent(old_sock, wait, &ctx);
        }
    }

    client.assert_no_packet(Duration::from_millis(60));
    for old_sock in &old_sockets {
        assert_socket_silent(old_sock, Duration::from_millis(10), "L9 final sweep");
    }
}

#[test]
fn l10_many_handshakes_over_long_day_answer_within_500ms() {
    const GROUPS: usize = 6;
    const HANDSHAKES_PER_GROUP: usize = 8;
    const TOTAL_HANDSHAKES: usize = GROUPS * HANDSHAKES_PER_GROUP;
    const GROUP_PAUSE: Duration = Duration::from_millis(1300);
    const REPLY_LIMIT: Duration = Duration::from_millis(500);

    assert!(TOTAL_HANDSHAKES >= 40);

    let _guard = lock_network();
    let cfg = shared_config();
    let mut rng = Xorshift64::new(0xA0B1_C2D3_E4F5_0617);

    // Ensure a clean interval after any handshake performed by an earlier test.
    std::thread::sleep(GROUP_PAUSE);

    let mut completed_handshakes = 0usize;

    for group in 0..GROUPS {
        if group > 0 {
            std::thread::sleep(GROUP_PAUSE);
        }

        let mut reusable_socket = if group % 2 == 0 {
            Some(UdpSocket::bind("127.0.0.1:0").expect("failed to bind group UDP socket"))
        } else {
            None
        };

        for in_group in 0..HANDSHAKES_PER_GROUP {
            let handshake_num = group * HANDSHAKES_PER_GROUP + in_group + 1;
            let mut client = match reusable_socket.take() {
                Some(sock) => WgClient::with_socket(cfg, sock),
                None => WgClient::new(cfg),
            };

            let size1 = match handshake_num % 6 {
                0 => 20,
                1 => 1400,
                _ => rng.range_usize(20, 1400),
            };
            let pkt1 = make_ipv4_packet(&mut rng, PHONE_IP, PEER_IP, size1);
            let expected1 = swap_ipv4_addrs(&pkt1);

            let started1 = Instant::now();
            client.send_ipv4_expect_handshake(&pkt1);
            let reply1 = client
                .recv_ipv4_until(started1 + REPLY_LIMIT, true)
                .unwrap_or_else(|| {
                    panic!(
                        "L10 handshake {handshake_num}/{TOTAL_HANDSHAKES} (group {}, item {}): no answer within {:?}",
                        group + 1,
                        in_group + 1,
                        REPLY_LIMIT
                    )
                });
            let elapsed1 = started1.elapsed();
            assert!(
                elapsed1 <= REPLY_LIMIT,
                "L10 handshake {handshake_num}/{TOTAL_HANDSHAKES}: reply took {:?}, limit is {:?}",
                elapsed1,
                REPLY_LIMIT
            );
            assert_eq!(
                reply1, expected1,
                "L10 handshake {handshake_num}/{TOTAL_HANDSHAKES}: first packet reply mismatch"
            );

            let size2 = rng.range_usize(20, 1400);
            let pkt2 = make_ipv4_packet(&mut rng, PHONE_IP, PEER_IP, size2);
            let expected2 = swap_ipv4_addrs(&pkt2);

            let started2 = Instant::now();
            client.send_ipv4_transport_only(&pkt2);
            let reply2 = client
                .recv_ipv4_until(started2 + REPLY_LIMIT, false)
                .unwrap_or_else(|| {
                    panic!(
                        "L10 handshake {handshake_num}/{TOTAL_HANDSHAKES}: post-handshake transport packet timed out after {:?}",
                        REPLY_LIMIT
                    )
                });
            let elapsed2 = started2.elapsed();
            assert!(
                elapsed2 <= REPLY_LIMIT,
                "L10 handshake {handshake_num}/{TOTAL_HANDSHAKES}: post-handshake reply took {:?}, limit is {:?}",
                elapsed2,
                REPLY_LIMIT
            );
            assert_eq!(
                reply2, expected2,
                "L10 handshake {handshake_num}/{TOTAL_HANDSHAKES}: post-handshake reply mismatch"
            );

            completed_handshakes += 1;

            if handshake_num == TOTAL_HANDSHAKES {
                let final_sizes: [usize; 5] = [20, 64, 512, 1280, 1400];
                for (extra_idx, &size) in final_sizes.iter().enumerate() {
                    let pkt = make_ipv4_packet(&mut rng, PHONE_IP, PEER_IP, size);
                    let expected = swap_ipv4_addrs(&pkt);
                    let started = Instant::now();
                    client.send_ipv4_transport_only(&pkt);
                    let reply = client
                        .recv_ipv4_until(started + REPLY_LIMIT, false)
                        .unwrap_or_else(|| {
                            panic!(
                                "L10 final check packet {extra_idx} (len {size}): timed out after {:?}",
                                REPLY_LIMIT
                            )
                        });
                    let elapsed = started.elapsed();
                    assert!(
                        elapsed <= REPLY_LIMIT,
                        "L10 final check packet {extra_idx}: reply took {:?}, limit is {:?}",
                        elapsed,
                        REPLY_LIMIT
                    );
                    assert_eq!(
                        reply, expected,
                        "L10 final check packet {extra_idx}: reply mismatch"
                    );
                }
                client.assert_no_packet(Duration::from_millis(60));
            }

            if group % 2 == 0 {
                reusable_socket = Some(client.into_socket());
            }
        }
    }

    assert_eq!(completed_handshakes, TOTAL_HANDSHAKES);
}
