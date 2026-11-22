import NetworkExtension

/// Starts and stops the local tunnel that lets the app reach its own iPhone.
protocol LocalTunnel: Sendable {
    func start() async throws
    func stop() async
}

struct SystemTunnel: LocalTunnel {
    static let providerID = "com.publikhq.ghost.tunnel"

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
