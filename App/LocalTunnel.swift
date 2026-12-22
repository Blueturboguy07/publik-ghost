import Foundation
import GhostCore
import NetworkExtension

/// Starts and stops the local tunnel that lets the app reach its own iPhone.
protocol LocalTunnel: Sendable {
    func start() async throws
    func stop() async
}

struct SystemTunnel: LocalTunnel {
    static let providerID = "com.publikhq.ghost.tunnel"

    /// False for an install signed with a free Apple ID, for example from Iris:
    /// Apple does not give those the packet tunnel permission. The profile in
    /// the app names what it permits. An App Store install has no profile.
    static let isPermitted: Bool = {
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
            let profile = try? Data(contentsOf: url)
        else { return true }
        return profile.range(of: Data("packet-tunnel-provider".utf8)) != nil
    }()

    func start() async throws {
        let manager: NETunnelProviderManager
        do {
            manager = try await NETunnelProviderManager.loadAllFromPreferences().first
                ?? NETunnelProviderManager()
            let configuration = NETunnelProviderProtocol()
            configuration.providerBundleIdentifier = Self.providerID
            configuration.serverAddress = "This iPhone"
            manager.protocolConfiguration = configuration
            manager.localizedDescription = "publik ghost"
            manager.isEnabled = true
            try await manager.saveToPreferences()
            try await manager.loadFromPreferences()
            if manager.connection.status != .connected {
                try manager.connection.startVPNTunnel()
            }
        } catch {
            throw LinkError(code: "vpn", detail: error.localizedDescription)
        }
        for _ in 0..<50 {
            if manager.connection.status == .connected { return }
            try await Task.sleep(for: .milliseconds(200))
        }
        throw LinkError(code: "vpn", detail: "timeout")
    }

    func stop() async {
        let manager = try? await NETunnelProviderManager.loadAllFromPreferences().first
        manager?.connection.stopVPNTunnel()
    }
}

/// The tunnel through the WireGuard app, for an install that cannot start its
/// own. The person turns it on there. The core is the other end of it.
struct WireGuardTunnel: LocalTunnel {
    static let appStore = URL(string: "https://apps.apple.com/app/wireguard/id1441195209")!

    private static var keys: String {
        URL.applicationSupportDirectory.appendingPathComponent("wireguard.keys").path
    }

    /// True while a tunnel gives this iPhone the address `PacketLoop.device`.
    static var isOn: Bool {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return false }
        defer { freeifaddrs(list) }
        let device = inet_addr(PacketLoop.device)
        return sequence(first: list, next: { $0?.pointee.ifa_next }).contains { entry in
            guard let address = entry?.pointee.ifa_addr, address.pointee.sa_family == UInt8(AF_INET)
            else { return false }
            return address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
                $0.pointee.sin_addr.s_addr == device
            }
        }
    }

    /// Writes the file that adds the tunnel to WireGuard. WireGuard shows the file name as the tunnel name.
    static func file() throws -> URL {
        try makeFolder()
        let text = take(ghost_loopback_config(keys)) ?? ""
        guard text.hasPrefix("ok|") else { throw CoreLink.parse(text) }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("publik-ghost.conf")
        try text.dropFirst(3).write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    func start() async throws {
        try Self.makeFolder()
        if let error = Self.take(ghost_loopback_start(Self.keys)) { throw CoreLink.parse(error) }
        guard Self.isOn else { throw LinkError(code: "wireguard") }
    }

    func stop() async {}

    private static func makeFolder() throws {
        try FileManager.default.createDirectory(
            at: .applicationSupportDirectory, withIntermediateDirectories: true)
    }

    private static func take(_ pointer: UnsafeMutablePointer<CChar>?) -> String? {
        guard let pointer else { return nil }
        defer { ghost_free_string(pointer) }
        return String(cString: pointer)
    }
}
