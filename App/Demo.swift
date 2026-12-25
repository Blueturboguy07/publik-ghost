import MapKit
import SwiftUI

/// Launch states for simulator screenshots: `-demo idle|connecting|ready|active|error`.
/// The simulator has no developer services, so the demo uses a link that does nothing.
enum Demo {
    static let center = CLLocationCoordinate2D(latitude: 41.8826, longitude: -87.6233)
    /// Where the demo route starts: 600 m south-west of `center`.
    static let routeStart = CLLocationCoordinate2D(latitude: 41.8786, longitude: -87.6290)
    /// True for a `-demo` launch (Debug builds only): simulator screenshots, with no sign-in.
    static var isOn: Bool {
        #if DEBUG
            ProcessInfo.processInfo.arguments.contains("-demo")
        #else
            false
        #endif
    }

    /// `-demo ask` shows the question "Route path there?".
    static var asks: Bool {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "-demo"), index + 1 < arguments.count else { return false }
        return arguments[index + 1] == "ask"
    }
    static let camera: MapCameraPosition = .region(
        MKCoordinateRegion(center: center, latitudinalMeters: 1800, longitudinalMeters: 1800))

    /// `-demo search` opens the search field with a sample query.
    static var searchQuery: String? {
        #if DEBUG
            ProcessInfo.processInfo.arguments.contains("search") ? "Wrigley Field" : nil
        #else
            nil
        #endif
    }

    /// `-demo-page 1` holds the animation of a setup step on its second screen.
    static var guidePage: Int? {
        #if DEBUG
            isOn ? UserDefaults.standard.object(forKey: "demo-page").flatMap { Int("\($0)") } : nil
        #else
            nil
        #endif
    }

    /// The VPN states: `-demo setup-get|setup-profile|setup-vpn|setup-vpn-off|setup-vpn-other|setup-vpn-profile|setup-vpn-done`.
    @MainActor
    static func tunnel() -> ClashTunnel? {
        #if DEBUG
            guard isOn else { return nil }
            let arguments = ProcessInfo.processInfo.arguments
            let state = arguments.first { $0.hasPrefix("setup-") } ?? ""
            let store = UserDefaults(suiteName: "demo-tunnel")!
            let isVPN = state.hasPrefix("setup-vpn")
            store.set(!isVPN && state != "setup-get" && state != "setup-profile", forKey: ClashTunnel.doneKey)
            store.set(isVPN, forKey: ClashTunnel.addedKey)
            var system = ClashTunnel.System()
            system.installed = { state != "setup-get" }
            system.open = { _ in false }
            system.probe = { state == "setup-vpn-done" ? .open : .silent }
            system.vpn = {
                state == "setup-vpn-other" ? .other : state == "setup-vpn-profile" ? .clashMi : .none
            }
            let tunnel = ClashTunnel(system: system, store: store)
            // `open` fails in the demo, so this shows what a failed try shows.
            if isVPN, state != "setup-vpn", state != "setup-vpn-done" {
                Task { try? await tunnel.start() }
            }
            return tunnel
        #else
            return nil
        #endif
    }

    /// `-demo setup-update` and `-demo setup-devmode` show the setup steps.
    /// Every demo state without `setup-` skips setup.
    @MainActor
    static func setup(tunnel: ClashTunnel) -> Setup? {
        #if DEBUG
            let arguments = ProcessInfo.processInfo.arguments
            guard let index = arguments.firstIndex(of: "-demo"), index + 1 < arguments.count else {
                return nil
            }
            let store = UserDefaults(suiteName: "demo")!
            store.set(arguments[index + 1] != "setup-devmode", forKey: Setup.confirmedKey)
            let setup = Setup(
                tunnel: tunnel,
                systemVersion: arguments[index + 1] == "setup-update"
                    ? 26 : GhostModel.minimumSystemVersion,
                store: store, paired: arguments[index + 1] != "setup-pair")
            // A setup demo state shows its step at launch, as after a tap on Connect.
            _ = setup.readyToConnect()
            return setup
        #else
            return nil
        #endif
    }

    @MainActor
    static func model() -> GhostModel? {
        #if DEBUG
            let arguments = ProcessInfo.processInfo.arguments
            guard let index = arguments.firstIndex(of: "-demo"), index + 1 < arguments.count else {
                return nil
            }
            let state = arguments[index + 1]
            let model = GhostModel(
                link: QuietLink(fails: state == "error", waits: state == "connecting"),
                tunnel: QuietTunnel(), image: QuietImage(), findPorts: { [] },
                pairingPath: NSTemporaryDirectory() + "demo/pairing.plist", usesKeepAlive: false,
                systemVersion: GhostModel.minimumSystemVersion,
                planner: QuietPlanner(), realLocation: { state == "ask" || state == "route" ? routeStart : nil })
            if state != "idle", state != "search" {
                Task {
                    await model.connect()
                    if state == "active" { await model.setLocation(center) }
                    if state == "route" {
                        await model.startRoute(to: center)
                        await model.advanceRoute(by: 40)
                        model.pauseRoute()
                    }
                }
            }
            return model
        #else
            return nil
        #endif
    }
}

#if DEBUG
    struct QuietLink: DeviceLink {
        var fails = false
        var waits = false
        func connect(pairingPath: String, port: UInt16, imageDirectory: String) async throws {
            if waits { try await Task.sleep(for: .seconds(600)) }
            if fails { throw LinkError(code: "devmode") }
        }
        func set(latitude: Double, longitude: Double) async throws {}
        func clear() async throws {}
        func disconnect() {}
    }

    struct QuietPlanner: RoutePlanner {
        func plan(from start: CLLocationCoordinate2D, to end: CLLocationCoordinate2D) async throws
            -> [CLLocationCoordinate2D]
        {
            [CLLocationCoordinate2D(latitude: start.latitude, longitude: end.longitude)]
        }
    }

    struct QuietTunnel: LocalTunnel {
        func start() async throws {}
    }

    struct QuietImage: DeveloperImage {
        var directory: URL { URL(fileURLWithPath: NSTemporaryDirectory()) }
        func isDownloaded() -> Bool { true }
        func download() async throws {}
    }
#endif
