import Foundation

/// The address where the iPhone answers itself through the local VPN.
enum Loopback {
    static let peer = "10.7.0.1"
    /// The address that Clash Mi gives to the iPhone.
    static let clashAddress = "172.19.0.1"

    enum Answer: Equatable { case open, refused, silent }
    enum VPN: Equatable { case none, clashMi, other }

    /// Opens a TCP connection to the pairing service, the first port that the core
    /// uses, and closes it.
    static func probe(
        host: String = peer, port: UInt16 = PairingPort.standard, milliseconds: Int32 = 1000
    ) async -> Answer {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: connectOnce(host, port, milliseconds))
            }
        }
    }

    private static func connectOnce(_ host: String, _ port: UInt16, _ milliseconds: Int32) -> Answer {
        let socket = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard socket >= 0 else { return .silent }
        defer { close(socket) }
        _ = fcntl(socket, F_SETFL, fcntl(socket, F_GETFL, 0) | O_NONBLOCK)
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        guard inet_pton(AF_INET, host, &address.sin_addr) == 1 else { return .silent }
        let started = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(socket, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        if started == 0 { return .open }
        if errno == ECONNREFUSED { return .refused }
        guard errno == EINPROGRESS else { return .silent }
        var event = pollfd(fd: socket, events: Int16(POLLOUT), revents: 0)
        guard poll(&event, 1, milliseconds) > 0 else { return .silent }
        var error: Int32 = 0
        var size = socklen_t(MemoryLayout<Int32>.size)
        getsockopt(socket, SOL_SOCKET, SO_ERROR, &error, &size)
        return error == 0 ? .open : error == ECONNREFUSED ? .refused : .silent
    }

    /// iOS does not tell an app which VPN is on, but the app can read the network
    /// interfaces. The tunnels of iOS itself have no IPv4 address.
    static func vpn() -> VPN {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return .none }
        defer { freeifaddrs(list) }
        var found: [(name: String, address: String)] = []
        for item in sequence(first: list, next: { $0?.pointee.ifa_next }) {
            guard let entry = item?.pointee, let address = entry.ifa_addr,
                address.pointee.sa_family == UInt8(AF_INET), entry.ifa_flags & UInt32(IFF_UP) != 0
            else { continue }
            var text = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            getnameinfo(
                address, socklen_t(address.pointee.sa_len), &text, socklen_t(text.count), nil, 0,
                NI_NUMERICHOST)
            found.append((String(cString: entry.ifa_name), String(cString: text)))
        }
        return vpn(in: found)
    }

    static func vpn(in interfaces: [(name: String, address: String)]) -> VPN {
        let tunnels = interfaces.filter { $0.name.hasPrefix("utun") }
        if tunnels.contains(where: { $0.address == clashAddress }) { return .clashMi }
        return tunnels.isEmpty ? .none : .other
    }
}
