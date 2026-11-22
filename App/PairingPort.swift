import Foundation

/// Finds the port of the pairing service of this iPhone.
/// iOS uses 49152. If that port fails, the app asks Bonjour for other ports.
enum PairingPort {
    static let standard: UInt16 = 49152

    @MainActor
    static func discover(seconds: Double = 3) async -> [UInt16] {
        let finder = Finder()
        return await finder.run(seconds: seconds)
    }

    @MainActor
    private final class Finder: NSObject, NetServiceBrowserDelegate, NetServiceDelegate {
        private let browser = NetServiceBrowser()
        private var services: [NetService] = []
        private var ports: [UInt16] = []

        func run(seconds: Double) async -> [UInt16] {
            browser.delegate = self
            browser.searchForServices(ofType: "_remotepairing._tcp.", inDomain: "local.")
            try? await Task.sleep(for: .seconds(seconds))
            browser.stop()
            services.forEach { $0.stop() }
            return ports
        }

        nonisolated func netServiceBrowser(
            _ browser: NetServiceBrowser, didFind service: NetService, moreComing: Bool
        ) {
            MainActor.assumeIsolated {
                services.append(service)
                service.delegate = self
                service.resolve(withTimeout: 2)
            }
        }

        nonisolated func netServiceDidResolveAddress(_ sender: NetService) {
            MainActor.assumeIsolated {
                if let port = UInt16(exactly: sender.port), port != PairingPort.standard,
                    !ports.contains(port)
                {
                    ports.append(port)
                }
            }
        }
    }
}
