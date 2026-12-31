import CoreLocation
import SwiftUI
import XCTest

@testable import publik_ghost

/// iOS and Clash Mi, as the tests want them.
@MainActor
private final class FakePhone {
    var installed = true
    var active = true
    var answer = Loopback.Answer.silent
    var vpn = Loopback.VPN.none
    var opens = true
    var opened: [URL] = []
    var waits = 0
    var probes = 0
    /// Runs before each check that waits for the person.
    var onWait: (Int) -> Void = { _ in }
    let store = UserDefaults(suiteName: "tunnel-tests-\(UUID().uuidString)")!

    var system: ClashTunnel.System {
        ClashTunnel.System(
            installed: { self.installed },
            open: {
                self.opened.append($0)
                return self.opens
            },
            active: { self.active },
            probe: {
                self.probes += 1
                return self.answer
            },
            vpn: { self.vpn },
            wait: {
                self.waits += 1
                self.onWait(self.waits)
                await Task.yield()
            })
    }

    func tunnel(added: Bool = true, done: Bool = false) -> ClashTunnel {
        store.set(added, forKey: ClashTunnel.addedKey)
        store.set(done, forKey: ClashTunnel.doneKey)
        return ClashTunnel(system: system, store: store)
    }
}

@MainActor
final class ClashTunnelTests: XCTestCase {
    private func vpnError(_ tunnel: ClashTunnel) async -> LinkError? {
        do {
            try await tunnel.start()
            return nil
        } catch { return error as? LinkError }
    }

    func testTheLinks() throws {
        // Clash Mi refuses the link with no address. It cuts the space, so its fields are empty.
        XCTAssertEqual(ClashMi.form.absoluteString, "clashmi://install-config?url=%20&overwrite=false")
        let items = try XCTUnwrap(URLComponents(url: ClashMi.form, resolvingAgainstBaseURL: false)?.queryItems)
        XCTAssertEqual(items.first { $0.name == "url" }?.value, " ")
        XCTAssertEqual(ClashMi.fields.map(\.name), ["Clash Profile Link", "Remark"])
        XCTAssertEqual(ClashMi.fields.map(\.value), ["https://publikhq.com/ghost/ghost.yaml", "Ghost"])
        XCTAssertEqual(ClashMi.connect.absoluteString, "clashmi://connect")
        XCTAssertEqual(ClashMi.store.host(), "apps.apple.com")
        XCTAssertTrue(ClashMi.store.path().hasSuffix("id6744321968"))
        XCTAssertEqual(
            Bundle.main.object(forInfoDictionaryKey: "LSApplicationQueriesSchemes") as? [String], ["clashmi"])
    }

    func testReadsEachState() {
        func read(
            _ installed: Bool, _ added: Bool, _ probe: Loopback.Answer, _ vpn: Loopback.VPN
        ) -> TunnelState {
            TunnelState.read(installed: installed, added: added, probe: probe, vpn: vpn)
        }
        XCTAssertEqual(read(false, false, .silent, .none), .notInstalled)
        XCTAssertEqual(read(true, false, .silent, .none), .notAdded)
        XCTAssertEqual(read(true, true, .silent, .none), .off)
        XCTAssertEqual(read(true, true, .silent, .other), .otherVPN)
        XCTAssertEqual(read(true, true, .silent, .clashMi), .noAnswer)
        XCTAssertEqual(read(true, true, .open, .clashMi), .ready)
        XCTAssertEqual(read(false, false, .open, .other), .ready)
        // The iPhone refuses the standard port: the core then asks Bonjour for others.
        XCTAssertEqual(read(true, true, .refused, .clashMi), .ready)
        // A router refuses: the VPN is off.
        XCTAssertEqual(read(true, true, .refused, .none), .off)
    }

    func testFindsTheVPNInTheNetworkInterfaces() {
        XCTAssertEqual(Loopback.vpn(in: [("lo0", "127.0.0.1"), ("en0", "192.168.1.4")]), .none)
        XCTAssertEqual(Loopback.vpn(in: [("en0", "10.0.0.2"), ("utun4", "172.19.0.1")]), .clashMi)
        XCTAssertEqual(Loopback.vpn(in: [("utun4", "10.8.0.2")]), .other)
    }

    func testTheProbeSeesAnOpenAndAClosedPort() async throws {
        let listener = socket(AF_INET, SOCK_STREAM, 0)
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var size = socklen_t(MemoryLayout<sockaddr_in>.size)
        withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                XCTAssertEqual(bind(listener, $0, size), 0)
                XCTAssertEqual(listen(listener, 1), 0)
                XCTAssertEqual(getsockname(listener, $0, &size), 0)
            }
        }
        let port = UInt16(bigEndian: address.sin_port)
        let open = await Loopback.probe(host: "127.0.0.1", port: port)
        XCTAssertEqual(open, .open)
        close(listener)
        let closed = await Loopback.probe(host: "127.0.0.1", port: port)
        XCTAssertEqual(closed, .refused)
        // 192.0.2.1 is a documentation address: nothing answers there.
        let silent = await Loopback.probe(host: "192.0.2.1", port: port, milliseconds: 200)
        XCTAssertEqual(silent, .silent)
    }

    func testDoesNotOpenClashMiWhenTheVPNWorks() async {
        let phone = FakePhone()
        phone.answer = .open
        let tunnel = phone.tunnel()
        let error = await vpnError(tunnel)
        XCTAssertNil(error)
        XCTAssertTrue(phone.opened.isEmpty)
        XCTAssertEqual(tunnel.state, .ready)
    }

    func testOpensClashMiAndContinuesWhenThePersonComesBack() async {
        let phone = FakePhone()
        let tunnel = phone.tunnel()
        // Away for much longer than the limit of checks, then back with the VPN on.
        phone.onWait = { count in
            if count == 1 {
                phone.active = false
                tunnel.appWentAway()
            }
            if count == 100 {
                phone.active = true
                tunnel.appCameBack()
            }
            if count == 103 { phone.answer = .open }
        }
        let error = await vpnError(tunnel)
        XCTAssertNil(error)
        XCTAssertEqual(phone.opened, [ClashMi.connect])
        XCTAssertEqual(phone.waits, 103)
        XCTAssertLessThan(phone.probes, 6)
        XCTAssertFalse(tunnel.waiting)
        XCTAssertFalse(tunnel.failed)
    }

    func testGivesUpAndNamesWhatIsMissing() async {
        let phone = FakePhone()
        let tunnel = phone.tunnel()
        XCTAssertEqual(tunnel.note, "Any other VPN must be off.")
        phone.onWait = { count in
            if count == 1 { tunnel.appWentAway() }
            if count == 2 { tunnel.appCameBack() }
        }
        var error = await vpnError(tunnel)
        XCTAssertEqual(error, LinkError(code: "vpn"))
        XCTAssertEqual(phone.waits, 1 + ClashTunnel.checksBack)
        XCTAssertFalse(tunnel.waiting)
        XCTAssertEqual(tunnel.note, "The VPN is off.")

        phone.onWait = { _ in }
        phone.vpn = .other
        error = await vpnError(tunnel)
        XCTAssertNotNil(error)
        XCTAssertEqual(tunnel.note, "Turn off your other VPN.")

        phone.vpn = .clashMi
        error = await vpnError(tunnel)
        XCTAssertNotNil(error)
        XCTAssertEqual(tunnel.note, "A different profile is on.")
    }

    func testFailsAtOnceWithoutClashMiOrWhenThePersonCancels() async {
        let phone = FakePhone()
        phone.installed = false
        var error = await vpnError(phone.tunnel())
        XCTAssertNotNil(error)
        XCTAssertTrue(phone.opened.isEmpty)
        phone.installed = true
        phone.opens = false
        error = await vpnError(phone.tunnel())
        XCTAssertNotNil(error)
        XCTAssertEqual(phone.waits, 0)
    }

    func testANewStartReplacesTheOneThatWaits() async {
        let phone = FakePhone()
        let tunnel = phone.tunnel()
        var second: Task<LinkError?, Never>?
        phone.onWait = { count in
            guard count == 1 else { return }
            phone.answer = .open
            second = Task { await self.vpnError(tunnel) }
        }
        _ = await vpnError(tunnel)
        let error = await second?.value
        XCTAssertNil(error)
        XCTAssertFalse(tunnel.waiting)
        XCTAssertFalse(tunnel.failed)
    }

    func testStepsForTheVPN() async {
        let phone = FakePhone()
        phone.installed = false
        let tunnel = phone.tunnel(added: false)
        let setup = Setup(tunnel: tunnel, systemVersion: 27, store: phone.store, paired: true)
        XCTAssertFalse(setup.readyToConnect())
        XCTAssertEqual(setup.step, .getClashMi)
        await tunnel.openStore()
        tunnel.appWentAway()
        phone.installed = true
        tunnel.appCameBack()
        XCTAssertEqual(setup.step, .addProfile)
        // The person comes back to copy the second value: the step must stay.
        for _ in ClashMi.fields {
            await tunnel.openForm()
            tunnel.appWentAway()
            tunnel.appCameBack()
            XCTAssertEqual(setup.step, .addProfile)
        }
        tunnel.confirmProfile()
        XCTAssertEqual(setup.step, .turnOnVPN)
        phone.answer = .open
        await tunnel.check()
        XCTAssertEqual(setup.step, .turnOnVPN, "the green check shows first")
        tunnel.finish()
        XCTAssertEqual(setup.step, .developerMode)
        setup.confirmDeveloperMode()
        XCTAssertNil(setup.step)
        XCTAssertEqual(phone.opened, [ClashMi.store, ClashMi.form, ClashMi.form])
        // The next launch remembers it.
        XCTAssertTrue(ClashTunnel(system: phone.system, store: phone.store).done)
    }

    func testLaterConnectTurnsTheVPNOnWithoutTheSteps() async {
        let phone = FakePhone()
        let tunnel = phone.tunnel(done: true)
        let setup = Setup(tunnel: tunnel, systemVersion: 27, store: phone.store, paired: true)
        setup.confirmDeveloperMode()
        XCTAssertTrue(setup.readyToConnect())
        phone.onWait = { if $0 == 2 { phone.answer = .open } }
        let model = GhostModel(
            link: QuietLink(), tunnel: tunnel, image: FakeImage(), findPorts: { [] },
            pairingPath: NSTemporaryDirectory() + "later/pairing.plist", usesKeepAlive: false, systemVersion: 27)
        await model.connect()
        XCTAssertEqual(model.phase, .ready)
        XCTAssertEqual(phone.opened, [ClashMi.connect])
        XCTAssertFalse(setup.isShown)
    }

    func testAFailedConnectShowsOnlyTheMissingStep() async {
        let phone = FakePhone()
        let tunnel = phone.tunnel(done: true)
        let setup = Setup(tunnel: tunnel, systemVersion: 27, store: phone.store, paired: true)
        setup.confirmDeveloperMode()
        let model = GhostModel(
            link: QuietLink(), tunnel: tunnel, image: FakeImage(), findPorts: { [] },
            pairingPath: NSTemporaryDirectory() + "later/pairing.plist", usesKeepAlive: false, systemVersion: 27)
        await model.connect()
        XCTAssertEqual(model.phase, .idle)
        XCTAssertTrue(model.tunnelIsOff)
        setup.tunnelIsOff()
        XCTAssertTrue(setup.isShown)
        XCTAssertEqual(setup.step, .turnOnVPN)
        tunnel.forgetProfile()
        XCTAssertEqual(setup.step, .addProfile)
        // The person removed Clash Mi: its profile is gone too.
        phone.installed = false
        await tunnel.check()
        XCTAssertEqual(setup.step, .getClashMi)
        // The VPN works again: only the VPN steps were open.
        phone.answer = .open
        await tunnel.check()
        tunnel.finish()
        XCTAssertNil(setup.step)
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

    func testABrokenConnectionGetsMoreTriesAndKeepsThePairing() async {
        let cut = LinkError(code: "dropped", detail: "Socket is not connected")
        let recovers = model(Script([cut, cut, nil]))
        await recovers.connect()
        XCTAssertEqual(recovers.phase, .ready)

        let script = Script([cut, cut, cut, nil])
        let fails = model(script)
        await fails.connect()
        XCTAssertEqual(fails.phase, .idle)
        XCTAssertFalse(fails.pairingIsInvalid)
        XCTAssertTrue(fails.connectionDropped)
        XCTAssertEqual(fails.detail, "dropped: Socket is not connected")
        let ports = await script.ports
        XCTAssertEqual(ports, [49152, 49152, 49152])
    }

    func testOnlyARefusalAsksForANewPairing() async {
        let script = Script([LinkError(code: "pairing"), nil])
        let model = model(script)
        await model.connect()
        XCTAssertTrue(model.pairingIsInvalid)
        XCTAssertFalse(model.connectionDropped)
        let ports = await script.ports
        XCTAssertEqual(ports.count, 1)
    }

    func testDoesNotConnectBeforeThePersonIsBackInTheApp() async {
        let script = Script([nil])
        var back: CheckedContinuation<Void, Never>?
        let model = GhostModel(
            link: ScriptLink(script: script), tunnel: QuietTunnel(), image: FakeImage(), findPorts: { [] },
            inFront: { await withCheckedContinuation { back = $0 } },
            pairingPath: NSTemporaryDirectory() + "ghost-tests/pairing.plist", usesKeepAlive: false,
            systemVersion: 27)
        let connecting = Task { await model.connect() }
        for _ in 0..<200 where back == nil { try? await Task.sleep(for: .milliseconds(10)) }
        let early = await script.ports
        XCTAssertTrue(early.isEmpty)
        back?.resume()
        await connecting.value
        XCTAssertEqual(model.phase, .ready)
    }

    func testThePairingStepWorksASecondTime() {
        let pairing = Pairing(path: NSTemporaryDirectory() + "second-pairing.plist", state: .done)
        pairing.start()
        XCTAssertEqual(pairing.state, .waiting)
        pairing.stop()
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
        let setup = Setup(tunnel: FakePhone().tunnel(done: true), systemVersion: 26, store: store(), paired: true)
        XCTAssertEqual(setup.step, .update)
        setup.confirmDeveloperMode()
        XCTAssertEqual(setup.step, .update)
    }

    func testDeveloperModeStepEndsWhenThePersonConfirms() {
        let defaults = store()
        let setup = Setup(tunnel: FakePhone().tunnel(done: true), systemVersion: 27, store: defaults, paired: true)
        XCTAssertEqual(setup.step, .developerMode)
        setup.confirmDeveloperMode()
        XCTAssertNil(setup.step)
        XCTAssertNil(Setup(tunnel: FakePhone().tunnel(done: true), systemVersion: 27, store: defaults, paired: true).step)
    }

    func testDeveloperModeStepReturnsWhenTheCoreSaysItIsOff() {
        let setup = Setup(tunnel: FakePhone().tunnel(done: true), systemVersion: 27, store: store(), paired: true)
        setup.confirmDeveloperMode()
        setup.developerModeIsOff()
        XCTAssertEqual(setup.step, .developerMode)
    }

    func testPairingStepComesLastAndReturnsWhenTheIPhoneRefusesThePairing() throws {
        let path = NSTemporaryDirectory() + "pair-\(UUID().uuidString).plist"
        let setup = Setup(tunnel: FakePhone().tunnel(done: true), systemVersion: 27, store: store(), pairingPath: path)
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
        let setup = Setup(tunnel: FakePhone().tunnel(done: true), systemVersion: 27, store: store(), paired: false)
        XCTAssertFalse(setup.isShown)
        XCTAssertFalse(setup.readyToConnect())
        XCTAssertTrue(setup.isShown)
        setup.close()
        XCTAssertFalse(setup.isShown)
        XCTAssertEqual(setup.step, .developerMode)
    }

    func testConnectDoesNotOpenTheStepsWhenTheIPhoneIsReady() {
        let setup = Setup(tunnel: FakePhone().tunnel(done: true), systemVersion: 27, store: store(), paired: true)
        setup.confirmDeveloperMode()
        XCTAssertTrue(setup.readyToConnect())
        XCTAssertFalse(setup.isShown)
    }

    func testAStepThatReturnsShowsInFrontOfTheMap() {
        let setup = Setup(tunnel: FakePhone().tunnel(done: true), systemVersion: 27, store: store(), paired: true)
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
            XCTAssertFalse(step.isTunnel)
            XCTAssertEqual(step.pages.last?.title, step.path.last)
        }
    }

    /// The longest step on a small iPhone: the buttons stay at the bottom of the screen.
    /// In a short step, and on a large screen, they are below the text.
    func testTheButtonsStayOnASmallScreen() async throws {
        let tunnel = FakePhone().tunnel(added: false)
        let setup = Setup(tunnel: tunnel, systemVersion: 27, store: store(), paired: true)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 375, height: 667)
        window.rootViewController = UIHostingController(rootView: StepPage(setup: setup))
        window.isHidden = false
        defer { window.isHidden = true }

        func list(_ view: UIView) -> UICollectionView? {
            view as? UICollectionView ?? view.subviews.lazy.compactMap { list($0) }.first
        }
        /// True when the page keeps the space for the buttons free at the bottom of its list, or does not.
        func atTheBottom(_ expected: Bool) async throws -> Bool {
            for _ in 0..<20 {
                try await Task.sleep(for: .milliseconds(500))
                if let list = list(window), (list.adjustedContentInset.bottom > 100) == expected { return true }
            }
            return false
        }

        XCTAssertEqual(setup.step, .addProfile)
        let small = try await atTheBottom(true)
        XCTAssertTrue(small, "the buttons are below the edge of the screen")
        tunnel.confirmProfile()
        XCTAssertEqual(setup.step, .turnOnVPN)
        let short = try await atTheBottom(false)
        XCTAssertTrue(short)
        tunnel.forgetProfile()
        let again = try await atTheBottom(true)
        XCTAssertTrue(again)
        window.frame.size = CGSize(width: 420, height: 1000)
        let large = try await atTheBottom(false)
        XCTAssertTrue(large, "a large screen must not change")
    }
}

private struct StepPage: View {
    let setup: Setup
    var body: some View {
        if let step = setup.step { SetupScreen(step: step, setup: setup) }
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

@MainActor
final class ReportTests: XCTestCase {
    func testTheIconHasReportABug() throws {
        let items = try XCTUnwrap(Bundle.main.object(forInfoDictionaryKey: "UIApplicationShortcutItems") as? [[String: Any]])
        XCTAssertEqual(items.map { $0["UIApplicationShortcutItemType"] as? String }, ["publik.report-a-bug"])
    }

    /// The core can put the place into an error text. The person sees it, but a report never has it.
    func testAReportHasNoPlace() async throws {
        XCTAssertEqual(PublikReport.appSlug, "ghost-ios")
        let error = LinkError(code: "lost", detail: "no answer to 41.8826, -87,6233 [52, 49]")
        let model = GhostModel(
            link: ScriptLink(script: Script([error])), tunnel: QuietTunnel(), image: FakeImage(), findPorts: { [] },
            pairingPath: NSTemporaryDirectory() + "report/pairing.plist", usesKeepAlive: false, systemVersion: 27)
        await model.connect()
        XCTAssertEqual(model.detail, "lost: no answer to 41.8826, -87,6233 [52, 49]")
        try await Task.sleep(for: .milliseconds(100))
        let sent = PublikReport.details
        XCTAssertTrue(sent.contains("Connection lost. Connect again. | lost: no answer to #, -# [#, #]"), sent)
        XCTAssertFalse(sent.contains("8826") || sent.contains("6233"), sent)
    }
}
