import NetworkExtension

final class PacketTunnelProvider: NEPacketTunnelProvider {
    override func startTunnel(options: [String: NSObject]?) async throws {
        let settings = NEPacketTunnelNetworkSettings(tunnelRemoteAddress: PacketLoop.peer)
        let ipv4 = NEIPv4Settings(addresses: [PacketLoop.device], subnetMasks: ["255.255.255.255"])
        ipv4.includedRoutes = [
            NEIPv4Route(destinationAddress: PacketLoop.peer, subnetMask: "255.255.255.255")
        ]
        settings.ipv4Settings = ipv4
        settings.mtu = 1500
        try await setTunnelNetworkSettings(settings)
        pump()
    }

    override func stopTunnel(with reason: NEProviderStopReason) async {}

    private func pump() {
        packetFlow.readPackets { [weak self] packets, protocols in
            guard let self else { return }
            var reflected: [Data] = []
            var families: [NSNumber] = []
            for (packet, family) in zip(packets, protocols) {
                if let packet = PacketLoop.reflect(packet) {
                    reflected.append(packet)
                    families.append(family)
                }
            }
            if !reflected.isEmpty {
                self.packetFlow.writePackets(reflected, withProtocols: families)
            }
            self.pump()
        }
    }
}
