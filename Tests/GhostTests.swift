import CoreLocation
import XCTest

@testable import publik_ghost

final class PacketLoopTests: XCTestCase {
    private func packet(from source: String, to destination: String) -> Data {
        var bytes = [UInt8](repeating: 0, count: 40)
        bytes[0] = 0x45
        bytes.replaceSubrange(12..<16, with: PacketLoop.address(source))
        bytes.replaceSubrange(16..<20, with: PacketLoop.address(destination))
        bytes[20] = 0xAB
        return Data(bytes)
    }

    func testSwapsTheTwoAddresses() throws {
        let out = try XCTUnwrap(PacketLoop.reflect(packet(from: "10.7.0.0", to: "10.7.0.1")))
        XCTAssertEqual(out, packet(from: "10.7.0.1", to: "10.7.0.0"))
    }

    func testDropsOtherPackets() {
        XCTAssertNil(PacketLoop.reflect(packet(from: "10.7.0.0", to: "8.8.8.8")))
        XCTAssertNil(PacketLoop.reflect(packet(from: "10.7.0.1", to: "10.7.0.0")))
        XCTAssertNil(PacketLoop.reflect(Data([0x45, 0, 0])))
        var ipv6 = packet(from: "10.7.0.0", to: "10.7.0.1")
        ipv6[0] = 0x60
        XCTAssertNil(PacketLoop.reflect(ipv6))
    }
}

private actor Script {
    var connectResults: [LinkError?]
    var ports: [UInt16] = []
    var sets: [CLLocationCoordinate2D] = []
    var clears = 0
    var failSet = false
    init(_ connectResults: [LinkError?]) { self.connectResults = connectResults }

    func connect(port: UInt16) throws {
        ports.append(port)
        if let error = connectResults.isEmpty ? nil : connectResults.removeFirst() { throw error }
    }
    func set(_ c: CLLocationCoordinate2D) throws {
        if failSet { throw LinkError(code: "lost") }
        sets.append(c)
    }
    func clear() { clears += 1 }
    func breakSet() { failSet = true }
}

private struct ScriptLink: DeviceLink {
    let script: Script
    func connect(pairingPath: String, port: UInt16, imageDirectory: String) async throws {
        try await script.connect(port: port)
    }
    func set(latitude: Double, longitude: Double) async throws {
        try await script.set(.init(latitude: latitude, longitude: longitude))
    }
    func clear() async throws { await script.clear() }
    func disconnect() {}
}

private final class FakeImage: DeveloperImage, @unchecked Sendable {
    var downloads = 0
    var directory: URL { URL(fileURLWithPath: NSTemporaryDirectory()) }
    func isDownloaded() -> Bool { downloads > 0 }
    func download() async throws { downloads += 1 }
}

@MainActor
final class GhostModelTests: XCTestCase {
    private let chicago = CLLocationCoordinate2D(latitude: 41.88, longitude: -87.62)

    private func model(
        _ script: Script, image: FakeImage = FakeImage(), ports: [UInt16] = [], system: Int = 27
    ) -> GhostModel {
        GhostModel(
            link: ScriptLink(script: script), tunnel: QuietTunnel(), image: image,
            findPorts: { ports },
            pairingPath: NSTemporaryDirectory() + "ghost-tests/pairing.plist", usesKeepAlive: false,
            systemVersion: system)
    }

    func testOlderSystemShowsUpdateAndDoesNotConnect() async {
        let script = Script([nil])
        let model = model(script, system: 26)
        await model.connect()
        XCTAssertEqual(model.phase, .idle)
        XCTAssertEqual(model.message, "Update to iOS 27.")
    }

    func testConnectSetStop() async {
        let script = Script([nil])
        let model = model(script)
        await model.connect()
        XCTAssertEqual(model.phase, .ready)
        await model.setLocation(chicago)
        XCTAssertEqual(model.phase, .active(chicago))
        await model.stop()
        XCTAssertEqual(model.phase, .ready)
        let clears = await script.clears
        XCTAssertEqual(clears, 1)
    }

    func testSetDoesNothingBeforeConnect() async {
        let script = Script([])
        let model = model(script)
        await model.setLocation(chicago)
        XCTAssertEqual(model.phase, .idle)
        let sets = await script.sets
        XCTAssertTrue(sets.isEmpty)
    }

    func testDownloadsTheImageOnlyWhenTheCoreAsks() async {
        let script = Script([LinkError(code: "image"), nil])
        let image = FakeImage()
        let model = model(script, image: image)
        await model.connect()
        XCTAssertEqual(model.phase, .ready)
        XCTAssertEqual(image.downloads, 1)
    }

    func testTriesBonjourPortsAfterTheStandardPort() async {
        let script = Script([LinkError(code: "unreachable"), nil])
        let model = model(script, ports: [50000])
        await model.connect()
        XCTAssertEqual(model.phase, .ready)
        let ports = await script.ports
        XCTAssertEqual(ports, [49152, 50000])
    }

    func testFailureShowsOneInstruction() async {
        let script = Script([LinkError(code: "devmode")])
        let model = model(script)
        await model.connect()
        XCTAssertEqual(model.phase, .idle)
        XCTAssertEqual(model.message, "Turn on Developer Mode in Settings › Privacy & Security.")
    }

    func testLostConnectionReturnsToIdle() async {
        let script = Script([nil])
        let model = model(script)
        await model.connect()
        await script.breakSet()
        await model.setLocation(chicago)
        XCTAssertEqual(model.phase, .idle)
        XCTAssertEqual(model.message, "Connection lost. Connect again.")
    }
}

@MainActor
final class SetupTests: XCTestCase {
    private func store() -> UserDefaults {
        let name = "setup-tests-\(UUID().uuidString)"
        return UserDefaults(suiteName: name)!
    }

    func testOlderSystemStaysOnUpdate() {
        let setup = Setup(systemVersion: 26, store: store(), paired: true)
        XCTAssertEqual(setup.step, .update)
        setup.confirmDeveloperMode()
        XCTAssertEqual(setup.step, .update)
    }

    func testDeveloperModeStepEndsWhenThePersonConfirms() {
        let defaults = store()
        let setup = Setup(systemVersion: 27, store: defaults, paired: true)
        XCTAssertEqual(setup.step, .developerMode)
        setup.confirmDeveloperMode()
        XCTAssertNil(setup.step)
        XCTAssertNil(Setup(systemVersion: 27, store: defaults, paired: true).step)
    }

    func testDeveloperModeStepReturnsWhenTheCoreSaysItIsOff() {
        let setup = Setup(systemVersion: 27, store: store(), paired: true)
        setup.confirmDeveloperMode()
        setup.developerModeIsOff()
        XCTAssertEqual(setup.step, .developerMode)
    }

    func testPairingStepComesLastAndReturnsWhenTheIPhoneRefusesThePairing() throws {
        let path = NSTemporaryDirectory() + "pair-\(UUID().uuidString).plist"
        let setup = Setup(systemVersion: 27, store: store(), pairingPath: path)
        XCTAssertEqual(setup.step, .developerMode)
        setup.confirmDeveloperMode()
        XCTAssertEqual(setup.step, .pair)
        setup.pairingDone()
        XCTAssertNil(setup.step)
        try Data("x".utf8).write(to: URL(fileURLWithPath: path))
        setup.pairingIsInvalid()
        XCTAssertEqual(setup.step, .pair)
        XCTAssertFalse(FileManager.default.fileExists(atPath: path))
    }

    func testTheMapComesFirstAndConnectOpensTheSteps() {
        let setup = Setup(systemVersion: 27, store: store(), paired: false)
        XCTAssertFalse(setup.isShown)
        XCTAssertFalse(setup.readyToConnect())
        XCTAssertTrue(setup.isShown)
        setup.close()
        XCTAssertFalse(setup.isShown)
        XCTAssertEqual(setup.step, .developerMode)
    }

    func testConnectDoesNotOpenTheStepsWhenTheIPhoneIsReady() {
        let setup = Setup(systemVersion: 27, store: store(), paired: true)
        setup.confirmDeveloperMode()
        XCTAssertTrue(setup.readyToConnect())
        XCTAssertFalse(setup.isShown)
    }

    func testAStepThatReturnsShowsInFrontOfTheMap() {
        let setup = Setup(systemVersion: 27, store: store(), paired: true)
        setup.confirmDeveloperMode()
        setup.developerModeIsOff()
        XCTAssertTrue(setup.isShown)
        setup.close()
        setup.confirmDeveloperMode()
        setup.pairingIsInvalid()
        XCTAssertTrue(setup.isShown)
        XCTAssertEqual(setup.step, .pair)
    }

    func testPairingReadsThePortNameAndRecordsFromTheCore() {
        let host = Pairing.parse("ok|50123\nABC-1\nname=publik ghost\nauthTag=a=b=\nver=26")
        XCTAssertEqual(
            host,
            Pairing.Host(
                port: 50123, name: "ABC-1",
                records: ["name": "publik ghost", "authTag": "a=b=", "ver": "26"]))
        XCTAssertNil(Pairing.parse("unreachable|no port"))
        XCTAssertNil(Pairing.parse("ok|0\nx"))
    }

    func testEachStepNamesThreePlacesAndThreeScreens() {
        for step in [SetupStep.update, .developerMode, .pair] {
            XCTAssertEqual(step.path.count, 3)
            XCTAssertEqual(step.pages.count, 3)
            XCTAssertEqual(step.pages.last?.title, step.path.last)
        }
    }
}

final class RoutePathTests: XCTestCase {
    private let a = CLLocationCoordinate2D(latitude: 41.0, longitude: -87.0)
    private let b = CLLocationCoordinate2D(latitude: 41.0, longitude: -86.99)
    private let c = CLLocationCoordinate2D(latitude: 41.01, longitude: -86.99)

    func testSpeedIs45MilesPerHourWithOneUpdateEachSecond() {
        XCTAssertEqual(RoutePath.speed, 20.1168, accuracy: 0.0001)
        XCTAssertEqual(RoutePath.interval, 1)
    }

    func testMeasuresThePathAndFindsPointsOnIt() throws {
        let path = try XCTUnwrap(RoutePath([a, b, c]))
        let first = RoutePath.distance(a, b)
        let second = RoutePath.distance(b, c)
        XCTAssertEqual(first, 839.2, accuracy: 1)
        XCTAssertEqual(second, 1111.9, accuracy: 1)
        XCTAssertEqual(path.distance, first + second, accuracy: 0.001)
        XCTAssertEqual(path.point(at: -5), a)
        XCTAssertEqual(path.point(at: path.distance + 5), c)
        // Half of the first segment: same latitude, half of the longitude.
        let half = path.point(at: first / 2)
        XCTAssertEqual(half.latitude, 41.0, accuracy: 0.0001)
        XCTAssertEqual(half.longitude, -86.995, accuracy: 0.0001)
        // After the corner the point is on the second segment.
        let later = path.point(at: first + second / 4)
        XCTAssertEqual(later.longitude, -86.99, accuracy: 0.0001)
        XCTAssertEqual(later.latitude, 41.0025, accuracy: 0.0001)
    }

    func testRefusesAPathThatIsTooShort() {
        XCTAssertNil(RoutePath([a]))
        XCTAssertNil(RoutePath([a, a]))
        XCTAssertNil(RoutePath([a, kCLLocationCoordinate2DInvalid]))
    }
}

private struct LinePlanner: RoutePlanner {
    var fails = false
    func plan(from start: CLLocationCoordinate2D, to end: CLLocationCoordinate2D) async throws
        -> [CLLocationCoordinate2D]
    {
        if fails { throw NoRoute() }
        return []
    }
}

@MainActor
final class RouteModelTests: XCTestCase {
    private let start = CLLocationCoordinate2D(latitude: 41.0, longitude: -87.0)
    private let end = CLLocationCoordinate2D(latitude: 41.0, longitude: -86.999)

    private func model(_ script: Script, planner: LinePlanner = LinePlanner(), real: CLLocationCoordinate2D?) -> GhostModel {
        GhostModel(
            link: ScriptLink(script: script), tunnel: QuietTunnel(), image: FakeImage(), findPorts: { [] },
            pairingPath: NSTemporaryDirectory() + "route/pairing.plist", usesKeepAlive: false, systemVersion: 27,
            planner: planner, realLocation: { real })
    }

    func testRouteStartsAtTheRealLocationAndMoves20MetresEachSecond() async {
        let script = Script([nil])
        let model = model(script, real: start)
        await model.connect()
        XCTAssertTrue(model.canRoute(to: end))
        XCTAssertFalse(model.canRoute(to: start))
        await model.startRoute(to: end)
        XCTAssertEqual(model.phase, .active(start))
        let length = RoutePath.distance(start, end)
        XCTAssertEqual(model.route?.path.distance ?? 0, length, accuracy: 0.001)

        await model.advanceRoute(by: 1)
        XCTAssertEqual(model.route?.traveled ?? 0, RoutePath.speed, accuracy: 0.001)
        guard case .active(let point) = model.phase else { return XCTFail("not active") }
        XCTAssertEqual(RoutePath.distance(start, point), RoutePath.speed, accuracy: 0.01)

        // Pause holds the place.
        model.pauseRoute()
        await model.advanceRoute(by: 1)
        XCTAssertEqual(model.route?.traveled ?? 0, RoutePath.speed, accuracy: 0.001)
        model.resumeRoute()
        model.pauseRoute()

        // Arrival: the route ends, and the iPhone holds the exact destination.
        model.resumeRoute()
        await model.advanceRoute(by: 600)
        XCTAssertNil(model.route)
        XCTAssertEqual(model.phase, .active(end))
        let sets = await script.sets
        XCTAssertEqual(sets.first, start)
        XCTAssertEqual(sets.last, end)
    }

    func testNextRouteStartsAtTheSimulatedLocation() async {
        let script = Script([nil])
        let model = model(script, real: nil)
        await model.connect()
        XCTAssertFalse(model.canRoute(to: end))
        await model.setLocation(start)
        XCTAssertTrue(model.canRoute(to: end))
        await model.startRoute(to: end)
        XCTAssertEqual(model.route?.path.coordinates.first, start)
        // Skip the route: a jump ends it.
        await model.setLocation(end)
        XCTAssertNil(model.route)
        XCTAssertEqual(model.phase, .active(end))
    }

    func testNoRoadRouteKeepsTheConnection() async {
        let script = Script([nil])
        let model = model(script, planner: LinePlanner(fails: true), real: start)
        await model.connect()
        await model.startRoute(to: end)
        XCTAssertNil(model.route)
        XCTAssertEqual(model.phase, .ready)
        XCTAssertEqual(model.message, "No road route there.")
    }

    func testStopEndsTheRouteAndALostLinkEndsIt() async {
        let script = Script([nil])
        let model = model(script, real: start)
        await model.connect()
        await model.startRoute(to: end)
        await model.stop()
        XCTAssertNil(model.route)
        XCTAssertEqual(model.phase, .ready)

        await model.startRoute(to: end)
        model.pauseRoute()
        model.resumeRoute()
        await script.breakSet()
        await model.advanceRoute(by: 1)
        XCTAssertNil(model.route)
        XCTAssertEqual(model.phase, .idle)
    }
}
