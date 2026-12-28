import CoreLocation
import Observation
import UIKit

enum Phase: Equatable {
    case idle
    case connecting
    case ready
    case active(CLLocationCoordinate2D)
}

extension CLLocationCoordinate2D: @retroactive Equatable {
    public static func == (a: Self, b: Self) -> Bool {
        a.latitude == b.latitude && a.longitude == b.longitude
    }
}

@MainActor
@Observable
final class GhostModel {
    private(set) var phase: Phase = .idle
    private(set) var busy = false
    private(set) var message: String? {
        didSet { if let message { PublikReport.message(message) } }
    }
    /// The technical reason from the core, for a failure with no clear cause.
    private(set) var detail: String? {
        didSet { if let detail { PublikReport.coreMessage(detail) } }
    }
    /// True after the iPhone refuses the saved pairing. The app shows the pairing step again.
    private(set) var pairingIsInvalid = false
    /// True after the connection opened and then broke. The saved pairing stays, and the
    /// person can choose to pair again.
    private(set) var connectionDropped = false
    /// The route that the iPhone follows now.
    private(set) var route: RouteProgress?
    /// True while the app asks for the road path.
    private(set) var planning = false
    /// True after the core reports that Developer Mode is off. The app shows the setup step again.
    private(set) var developerModeIsOff = false
    /// True after the local VPN did not start. The app shows the step that is missing.
    private(set) var tunnelIsOff = false

    private let link: DeviceLink
    private let tunnel: LocalTunnel
    private let image: DeveloperImage
    private let findPorts: @MainActor () async -> [UInt16]
    private let inFront: @MainActor () async -> Void
    private let pairingPath: String
    @ObservationIgnored private lazy var keepAlive = KeepAlive()
    private let usesKeepAlive: Bool
    private let systemVersion: Int
    private let planner: RoutePlanner
    private let realLocation: (@MainActor () -> CLLocationCoordinate2D?)?
    @ObservationIgnored private var routeTask: Task<Void, Never>?

    /// The first iOS version that lets an app pair with its own iPhone.
    static let minimumSystemVersion = 27

    init(
        link: DeviceLink = CoreLink(),
        tunnel: LocalTunnel,
        image: DeveloperImage = RemoteDeveloperImage(),
        findPorts: @escaping @MainActor () async -> [UInt16] = { await PairingPort.discover() },
        inFront: @escaping @MainActor () async -> Void = { await GhostModel.waitUntilInFront() },
        pairingPath: String = GhostModel.defaultPairingPath,
        usesKeepAlive: Bool = true,
        systemVersion: Int = ProcessInfo.processInfo.operatingSystemVersion.majorVersion,
        planner: RoutePlanner = AppleRoutePlanner(),
        realLocation: (@MainActor () -> CLLocationCoordinate2D?)? = nil
    ) {
        self.planner = planner
        self.realLocation = realLocation
        self.link = link
        self.tunnel = tunnel
        self.image = image
        self.findPorts = findPorts
        self.inFront = inFront
        self.pairingPath = pairingPath
        self.usesKeepAlive = usesKeepAlive
        self.systemVersion = systemVersion
    }

    /// The pairing ends while the person is in Settings. iOS then suspends the app and
    /// cuts its connections, so a connection must not start before the person is back.
    static func waitUntilInFront() async {
        while UIApplication.shared.applicationState == .background {
            try? await Task.sleep(for: .milliseconds(250))
        }
    }

    nonisolated static var defaultPairingPath: String {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("pairing.plist").path
    }

    var isActive: Bool {
        if case .active = phase { return true }
        return false
    }

    func connect() async {
        guard phase == .idle else { return }
        guard systemVersion >= Self.minimumSystemVersion else {
            message = Self.text(for: "system")
            return
        }
        phase = .connecting
        message = nil
        detail = nil
        developerModeIsOff = false
        pairingIsInvalid = false
        tunnelIsOff = false
        connectionDropped = false
        if usesKeepAlive { keepAlive.askPermission() }
        do {
            try FileManager.default.createDirectory(
                atPath: (pairingPath as NSString).deletingLastPathComponent,
                withIntermediateDirectories: true)
            await inFront()
            try await tunnel.start()
            try await openLink()
            phase = .ready
        } catch {
            fail(error)
        }
    }

    /// The person can leave the app while it connects, so a broken connection gets more tries.
    static let triesAfterDrop = 2

    /// Tries the standard port, then the ports from Bonjour. Downloads the
    /// developer image only when the core reports that it is necessary.
    private func openLink() async throws {
        var ports = [PairingPort.standard]
        var index = 0
        var downloaded = false
        var drops = 0
        while true {
            do {
                try await link.connect(
                    pairingPath: pairingPath, port: ports[index],
                    imageDirectory: image.directory.path)
                return
            } catch let error as LinkError {
                if error.code == "image", !downloaded, !image.isDownloaded() {
                    downloaded = true
                    try await image.download()
                    continue
                }
                if error.code == "dropped", drops < Self.triesAfterDrop {
                    drops += 1
                    try? await Task.sleep(for: .milliseconds(500))
                    await inFront()
                    continue
                }
                if error.code == "unreachable" {
                    if index == 0 { ports += await findPorts() }
                    index += 1
                    if index < ports.count { continue }
                }
                throw error
            }
        }
    }

    /// Where a route starts: the simulated location, or the real location.
    var origin: CLLocationCoordinate2D? {
        if case .active(let coordinate) = phase { return coordinate }
        if let realLocation { return realLocation() }
        return usesKeepAlive ? keepAlive.current : nil
    }

    /// False when there is no start, or the place is too near for a route.
    func canRoute(to destination: CLLocationCoordinate2D) -> Bool {
        guard let origin else { return false }
        return RoutePath.distance(origin, destination) >= RoutePath.minimumDistance
    }

    /// Follows the road from `origin` to `destination` at 45 mph.
    func startRoute(to destination: CLLocationCoordinate2D) async {
        guard phase != .idle, phase != .connecting, !busy, let start = origin else { return }
        busy = true
        planning = true
        message = nil
        detail = nil
        defer {
            busy = false
            planning = false
        }
        cancelRoute()
        do {
            let road: [CLLocationCoordinate2D]
            do {
                road = try await planner.plan(from: start, to: destination)
            } catch {
                message = "No road route there."
                return
            }
            // The road starts and ends at the nearest street. The route starts
            // and ends at the exact places.
            guard let path = RoutePath([start] + road + [destination]) else {
                message = "No road route there."
                return
            }
            try await link.set(latitude: start.latitude, longitude: start.longitude)
            phase = .active(start)
            if usesKeepAlive { keepAlive.start() }
            route = RouteProgress(path: path)
            runRoute()
        } catch {
            fail(error)
        }
    }

    func pauseRoute() {
        guard route != nil else { return }
        routeTask?.cancel()
        routeTask = nil
        route?.paused = true
    }

    func resumeRoute() {
        guard route?.paused == true else { return }
        route?.paused = false
        runRoute()
    }

    /// Moves the iPhone along the route by `seconds` of travel and sends the new location.
    func advanceRoute(by seconds: Double) async {
        guard let current = route, !current.paused else { return }
        let traveled = min(current.path.distance, current.traveled + RoutePath.speed * seconds)
        let point = current.path.point(at: traveled)
        do {
            try await link.set(latitude: point.latitude, longitude: point.longitude)
        } catch {
            if route?.id == current.id { fail(error) }
            return
        }
        // Stop or a new route can arrive while the location is on its way.
        guard route?.id == current.id else { return }
        phase = .active(point)
        if traveled >= current.path.distance {
            cancelRoute()
        } else {
            route?.traveled = traveled
        }
    }

    private func runRoute() {
        routeTask?.cancel()
        routeTask = Task { [weak self] in
            let clock = ContinuousClock()
            var last = clock.now
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(RoutePath.interval))
                guard let self, !Task.isCancelled else { return }
                let now = clock.now
                let elapsed = (now - last) / .seconds(1)
                last = now
                // After a delay the iPhone continues from where it is. It does not jump ahead.
                await self.advanceRoute(by: min(elapsed, 2 * RoutePath.interval))
                if self.route == nil { return }
            }
        }
    }

    private func cancelRoute() {
        routeTask?.cancel()
        routeTask = nil
        route = nil
    }

    func setLocation(_ coordinate: CLLocationCoordinate2D) async {
        guard phase != .idle, phase != .connecting, !busy else { return }
        cancelRoute()
        busy = true
        message = nil
        detail = nil
        defer { busy = false }
        do {
            try await link.set(latitude: coordinate.latitude, longitude: coordinate.longitude)
            phase = .active(coordinate)
            if usesKeepAlive { keepAlive.start() }
        } catch {
            fail(error)
        }
    }

    func stop() async {
        guard isActive, !busy else { return }
        cancelRoute()
        busy = true
        defer { busy = false }
        do {
            try await link.clear()
            phase = .ready
            if usesKeepAlive { keepAlive.stop() }
        } catch {
            fail(error)
        }
    }

    private func fail(_ error: Error) {
        cancelRoute()
        link.disconnect()
        if usesKeepAlive { keepAlive.stop() }
        phase = .idle
        let code = (error as? LinkError)?.code ?? "lost"
        message = Self.text(for: code)
        let reason = (error as? LinkError)?.detail ?? ""
        detail = reason.isEmpty ? nil : "\(code): \(reason)"
        developerModeIsOff = code == "devmode"
        pairingIsInvalid = code == "pairing"
        tunnelIsOff = code == "vpn"
        connectionDropped = code == "dropped"
    }

    /// One short instruction for each failure.
    static func text(for code: String) -> String {
        switch code {
        case "system": "Update to iOS 27."
        case "vpn": "The VPN is off."
        case "unreachable": "Turn on Wi-Fi, then try again."
        case "dropped": "The connection stopped. Stay in this app. Turn the VPN in Clash Mi off and on, then connect again."
        case "pairing": "Pair this iPhone again."
        case "devmode": "Turn on Developer Mode in Settings › Privacy & Security."
        case "image": "Setup needs internet. Try again."
        default: "Connection lost. Connect again."
        }
    }
}
