import Foundation
import XCTest
@testable import publik_ghost

final class TunnelSetupTests: XCTestCase {
    private func makeStore() -> (UserDefaults, String) {
        let suite = "publik_ghost.TunnelSetupTests.\(UUID().uuidString)"
        guard let store = UserDefaults(suiteName: suite) else {
            fatalError("Could not create isolated UserDefaults suite: \(suite)")
        }
        store.removePersistentDomain(forName: suite)
        return (store, suite)
    }

    private func makeTempPairingPath() -> String {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("publik-ghost-pairing-\(UUID().uuidString).plist")
            .path
    }

    private func parseWireGuardConfig(_ text: String) -> [String: [String: String]] {
        var sections: [String: [String: String]] = [:]
        var currentSection: String?
        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty || line.hasPrefix("#") || line.hasPrefix(";") {
                continue
            }
            if line.hasPrefix("[") && line.hasSuffix("]") {
                let name = String(line.dropFirst().dropLast())
                    .trimmingCharacters(in: .whitespaces)
                currentSection = name
                if sections[name] == nil {
                    sections[name] = [:]
                }
                continue
            }
            guard let section = currentSection, let eq = line.firstIndex(of: "=") else {
                continue
            }
            let key = String(line[..<eq]).trimmingCharacters(in: .whitespaces)
            let value = String(line[line.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
            sections[section, default: [:]][key] = value
        }
        return sections
    }

    // MARK: - S1: Step ordering and gating

    @MainActor
    func testS1_fullOrderUpdateDeveloperModePairWireGuardThenReady() {
        let (store, suite) = makeStore()
        defer { store.removePersistentDomain(forName: suite) }
        let pairingPath = makeTempPairingPath()
        defer { try? FileManager.default.removeItem(atPath: pairingPath) }

        let oldOS = Setup(
            systemVersion: 26,
            store: store,
            paired: false,
            pairingPath: pairingPath,
            ownTunnel: false
        )
        XCTAssertEqual(oldOS.step, .update)

        let readyOS = Setup(
            systemVersion: 27,
            store: store,
            paired: false,
            pairingPath: pairingPath,
            ownTunnel: false
        )
        XCTAssertEqual(readyOS.step, .developerMode)

        readyOS.confirmDeveloperMode()
        XCTAssertEqual(readyOS.step, .pair)

        readyOS.pairingDone()
        XCTAssertEqual(readyOS.step, .wireGuard)

        readyOS.wireGuardIsOn()
        XCTAssertNil(readyOS.step)
    }

    @MainActor
    func testS1_eachStepShowsOnlyAfterAllEarlierStepsComplete() {
        let (store, suite) = makeStore()
        defer { store.removePersistentDomain(forName: suite) }
        let pairingPath = makeTempPairingPath()
        defer { try? FileManager.default.removeItem(atPath: pairingPath) }

        let unconfirmedDevEvenIfPaired = Setup(
            systemVersion: 27,
            store: store,
            paired: true,
            pairingPath: pairingPath,
            ownTunnel: false
        )
        XCTAssertEqual(unconfirmedDevEvenIfPaired.step, .developerMode)

        unconfirmedDevEvenIfPaired.confirmDeveloperMode()
        XCTAssertEqual(unconfirmedDevEvenIfPaired.step, .wireGuard)

        unconfirmedDevEvenIfPaired.wireGuardIsOn()
        XCTAssertNil(unconfirmedDevEvenIfPaired.step)

        let outdatedEvenAfterEverythingDone = Setup(
            systemVersion: 26,
            store: store,
            paired: true,
            pairingPath: pairingPath,
            ownTunnel: false
        )
        XCTAssertEqual(
            outdatedEvenAfterEverythingDone.step,
            .update,
            "iOS below 27 must always require update first"
        )

        let (freshStore, freshSuite) = makeStore()
        defer { freshStore.removePersistentDomain(forName: freshSuite) }
        let newerOS = Setup(
            systemVersion: 28,
            store: freshStore,
            paired: false,
            pairingPath: pairingPath,
            ownTunnel: false
        )
        XCTAssertEqual(newerOS.step, .developerMode)
        newerOS.confirmDeveloperMode()
        XCTAssertEqual(newerOS.step, .pair)
        newerOS.pairingDone()
        XCTAssertEqual(newerOS.step, .wireGuard)
        newerOS.wireGuardIsOn()
        XCTAssertNil(newerOS.step)

        let allSteps: [SetupStep] = [.update, .developerMode, .pair, .wireGuard]
        for step in allSteps {
            XCTAssertFalse(step.title.isEmpty, "Step \(step) must have a non-empty title")
            _ = step.path
            _ = step.pages
        }
        XCTAssertEqual(
            Set(allSteps.map(\.title)).count,
            allSteps.count,
            "Each setup step should have a distinct title"
        )
    }

    // MARK: - S2: ownTunnel: true never shows WireGuard step

    @MainActor
    func testS2_ownTunnelTrueNeverShowsWireGuardStep() {
        let (store, suite) = makeStore()
        defer { store.removePersistentDomain(forName: suite) }
        let pairingPath = makeTempPairingPath()
        defer { try? FileManager.default.removeItem(atPath: pairingPath) }

        let oldOS = Setup(
            systemVersion: 26,
            store: store,
            paired: false,
            pairingPath: pairingPath,
            ownTunnel: true
        )
        XCTAssertEqual(oldOS.step, .update)

        let setup = Setup(
            systemVersion: 27,
            store: store,
            paired: false,
            pairingPath: pairingPath,
            ownTunnel: true
        )
        XCTAssertEqual(setup.step, .developerMode)

        setup.confirmDeveloperMode()
        XCTAssertEqual(setup.step, .pair)

        setup.pairingDone()
        XCTAssertNil(setup.step, "With ownTunnel: true, ready state must follow pairing directly")

        setup.pairingIsInvalid()
        XCTAssertEqual(setup.step, .pair)
        setup.pairingDone()
        XCTAssertNil(setup.step)

        setup.developerModeIsOff()
        XCTAssertEqual(setup.step, .developerMode)
        setup.confirmDeveloperMode()
        XCTAssertNil(setup.step)

        let restarted = Setup(
            systemVersion: 27,
            store: store,
            paired: true,
            pairingPath: pairingPath,
            ownTunnel: true
        )
        XCTAssertNil(restarted.step)
    }

    // MARK: - S3: ownTunnel: false shows WireGuard until confirmed and persists across restart

    @MainActor
    func testS3_ownTunnelFalseShowsWireGuardUntilOnAndPersistsAcrossRestart() {
        let (store, suite) = makeStore()
        defer { store.removePersistentDomain(forName: suite) }
        let pairingPath = makeTempPairingPath()
        defer { try? FileManager.default.removeItem(atPath: pairingPath) }

        let firstLaunch = Setup(
            systemVersion: 27,
            store: store,
            paired: false,
            pairingPath: pairingPath,
            ownTunnel: false
        )
        XCTAssertEqual(firstLaunch.step, .developerMode)
        firstLaunch.confirmDeveloperMode()
        XCTAssertEqual(firstLaunch.step, .pair)
        firstLaunch.pairingDone()
        XCTAssertEqual(firstLaunch.step, .wireGuard)

        let restartedBeforeConfirm = Setup(
            systemVersion: 27,
            store: store,
            paired: true,
            pairingPath: pairingPath,
            ownTunnel: false
        )
        XCTAssertEqual(
            restartedBeforeConfirm.step,
            .wireGuard,
            "WireGuard step must remain until wireGuardIsOn() is called"
        )

        restartedBeforeConfirm.wireGuardIsOn()
        XCTAssertNil(restartedBeforeConfirm.step)

        let restartedAfterConfirm = Setup(
            systemVersion: 27,
            store: store,
            paired: true,
            pairingPath: pairingPath,
            ownTunnel: false
        )
        XCTAssertNil(
            restartedAfterConfirm.step,
            "WireGuard confirmation must persist in store across app restarts"
        )

        let (otherStore, otherSuite) = makeStore()
        defer { otherStore.removePersistentDomain(forName: otherSuite) }
        let cleanInstall = Setup(
            systemVersion: 27,
            store: otherStore,
            paired: true,
            pairingPath: pairingPath,
            ownTunnel: false
        )
        cleanInstall.confirmDeveloperMode()
        XCTAssertEqual(
            cleanInstall.step,
            .wireGuard,
            "A different store must not inherit wireGuardIsOn() state"
        )
    }

    // MARK: - S4: Losing pairing or Developer Mode brings back only that step

    @MainActor
    func testS4_losingPairingBringsBackPairAndNotWireGuard() throws {
        let (store, suite) = makeStore()
        defer { store.removePersistentDomain(forName: suite) }
        let pairingPath = makeTempPairingPath()
        defer { try? FileManager.default.removeItem(atPath: pairingPath) }

        try Data("dummy-pairing".utf8).write(to: URL(fileURLWithPath: pairingPath))
        XCTAssertTrue(FileManager.default.fileExists(atPath: pairingPath))

        let setup = Setup(
            systemVersion: 27,
            store: store,
            paired: true,
            pairingPath: pairingPath,
            ownTunnel: false
        )
        setup.confirmDeveloperMode()
        XCTAssertEqual(setup.step, .wireGuard)
        setup.wireGuardIsOn()
        XCTAssertNil(setup.step)

        setup.pairingIsInvalid()
        XCTAssertEqual(setup.step, .pair)
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: pairingPath),
            "pairingIsInvalid() must remove the pairing file"
        )

        setup.pairingDone()
        XCTAssertNil(
            setup.step,
            "Re-pairing must return directly to ready without showing WireGuard again"
        )

        let restartedUnpaired = Setup(
            systemVersion: 27,
            store: store,
            paired: false,
            pairingPath: pairingPath,
            ownTunnel: false
        )
        XCTAssertEqual(restartedUnpaired.step, .pair)
        restartedUnpaired.pairingDone()
        XCTAssertNil(restartedUnpaired.step)
    }

    @MainActor
    func testS4_losingDeveloperModeBringsBackDeveloperModeAndNotWireGuard() {
        let (store, suite) = makeStore()
        defer { store.removePersistentDomain(forName: suite) }
        let pairingPath = makeTempPairingPath()
        defer { try? FileManager.default.removeItem(atPath: pairingPath) }

        let setup = Setup(
            systemVersion: 27,
            store: store,
            paired: true,
            pairingPath: pairingPath,
            ownTunnel: false
        )
        setup.confirmDeveloperMode()
        setup.wireGuardIsOn()
        XCTAssertNil(setup.step)

        setup.developerModeIsOff()
        XCTAssertEqual(setup.step, .developerMode)

        setup.confirmDeveloperMode()
        XCTAssertNil(
            setup.step,
            "Re-enabling Developer Mode must return to ready without showing WireGuard again"
        )

        setup.pairingIsInvalid()
        setup.developerModeIsOff()
        XCTAssertEqual(setup.step, .developerMode)
        setup.confirmDeveloperMode()
        XCTAssertEqual(setup.step, .pair)
        setup.pairingDone()
        XCTAssertNil(setup.step)
    }

    // MARK: - S5: GhostModel.text(for:)

    @MainActor
    func testS5_ghostModelTextForWireGuardNamesWireGuardAndPublikGhostAndDiffersFromVpn() {
        let wgText = GhostModel.text(for: "wireguard")
        let vpnText = GhostModel.text(for: "vpn")

        XCTAssertFalse(wgText.isEmpty)
        XCTAssertFalse(vpnText.isEmpty)
        XCTAssertTrue(
            wgText.contains("WireGuard"),
            "Text for \"wireguard\" must name WireGuard, got: \(wgText)"
        )
        XCTAssertTrue(
            wgText.contains("publik-ghost"),
            "Text for \"wireguard\" must name \"publik-ghost\", got: \(wgText)"
        )
        XCTAssertNotEqual(
            wgText,
            vpnText,
            "Text for \"wireguard\" must differ from text for \"vpn\""
        )
    }

    // MARK: - S6: SystemTunnel.isPermitted in simulator

    @MainActor
    func testS6_systemTunnelIsPermittedInSimulator() {
        XCTAssertTrue(SystemTunnel.isPermitted)
    }

    // MARK: - S7: WireGuardTunnel.file()

    @MainActor
    func testS7_wireGuardTunnelFileWritesStableConfWithExpectedSectionsAndAddresses() throws {
        let url1 = try WireGuardTunnel.file()
        XCTAssertTrue(
            url1.lastPathComponent.hasSuffix(".conf"),
            "Config file name must end with .conf, got: \(url1.lastPathComponent)"
        )
        XCTAssertTrue(FileManager.default.fileExists(atPath: url1.path))
        let text1 = try String(contentsOf: url1, encoding: .utf8)
        XCTAssertFalse(text1.isEmpty)

        let url2 = try WireGuardTunnel.file()
        XCTAssertTrue(url2.lastPathComponent.hasSuffix(".conf"))
        let text2 = try String(contentsOf: url2, encoding: .utf8)
        XCTAssertEqual(text1, text2, "WireGuardTunnel.file() must write the same text on each call")

        let sections = parseWireGuardConfig(text1)
        let interfaceSection = try XCTUnwrap(sections["Interface"], "Missing [Interface] section")
        let peerSection = try XCTUnwrap(sections["Peer"], "Missing [Peer] section")

        let privateKeyB64 = try XCTUnwrap(interfaceSection["PrivateKey"], "Missing PrivateKey")
        let privateKeyData = try XCTUnwrap(Data(base64Encoded: privateKeyB64), "Invalid PrivateKey base64")
        XCTAssertEqual(privateKeyData.count, 32)

        let address = try XCTUnwrap(interfaceSection["Address"], "Missing Address")
        XCTAssertFalse(PacketLoop.device.isEmpty)
        XCTAssertTrue(
            address == PacketLoop.device || address == "\(PacketLoop.device)/32",
            "Address (\(address)) must match PacketLoop.device (\(PacketLoop.device))"
        )

        let publicKeyB64 = try XCTUnwrap(peerSection["PublicKey"], "Missing PublicKey")
        let publicKeyData = try XCTUnwrap(Data(base64Encoded: publicKeyB64), "Invalid PublicKey base64")
        XCTAssertEqual(publicKeyData.count, 32)

        let allowedIPsRaw = try XCTUnwrap(peerSection["AllowedIPs"], "Missing AllowedIPs")
        let allowedEntries = allowedIPsRaw
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
        XCTAssertFalse(PacketLoop.peer.isEmpty)
        XCTAssertTrue(
            allowedEntries.contains(PacketLoop.peer)
                || allowedEntries.contains("\(PacketLoop.peer)/32"),
            "AllowedIPs (\(allowedIPsRaw)) must contain PacketLoop.peer (\(PacketLoop.peer))"
        )

        let endpoint = try XCTUnwrap(peerSection["Endpoint"], "Missing Endpoint")
        XCTAssertTrue(
            endpoint.hasPrefix("127.0.0.1:"),
            "Endpoint must be on 127.0.0.1, got: \(endpoint)"
        )
        let portString = String(endpoint.dropFirst("127.0.0.1:".count))
        let port = try XCTUnwrap(UInt16(portString), "Endpoint port must be valid UInt16: \(endpoint)")
        XCTAssertNotEqual(port, 0, "Endpoint port must be non-zero")
    }

    // MARK: - S8: WireGuardTunnel().start() fails with LinkError code "wireguard"

    @MainActor
    func testS8_wireGuardTunnelStartFailsWithWireguardLinkErrorWhenTunnelIsOff() async {
        do {
            _ = try await WireGuardTunnel().start()
            XCTFail("Expected WireGuardTunnel().start() to throw LinkError when no WireGuard tunnel is active")
        } catch let error as LinkError {
            XCTAssertEqual(error.code, "wireguard")
            XCTAssertFalse(error.detail.isEmpty)
            XCTAssertEqual(error, error)
        } catch {
            XCTFail("Expected LinkError with code \"wireguard\", got: \(error)")
        }
    }
}
