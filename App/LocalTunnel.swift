import Foundation
import Observation
import UIKit

/// Lets the app reach the iPhone it runs on, at `Loopback.peer`.
@MainActor
protocol LocalTunnel {
    func start() async throws
}

/// The free App Store app Clash Mi supplies the local VPN. Ghost cannot have its
/// own: a free Apple ID cannot sign an app with a VPN extension.
enum ClashMi {
    static let store = URL(string: "https://apps.apple.com/app/clash-mi/id6744321968")!
    static let connect = URL(string: "clashmi://connect")!
    /// The public address of `clash-mi/ghost.yaml`.
    static let profile = "https://publikhq.com/ghost/ghost.yaml"
    static let profileName = "Ghost"

    /// Opens the empty form "Add Profile Link" in Clash Mi. The person pastes the two
    /// values there. The link must have an address, and Clash Mi removes the space.
    /// `overwrite=false` keeps the DNS servers of the profile. Without it, Clash Mi
    /// answers with addresses that are not in the VPN, and no website opens.
    static let form = URL(string: "clashmi://install-config?url=%20&overwrite=false")!

    /// A field of the form: its name in Clash Mi 1.0.34 (English) and what goes into it.
    struct Field: Equatable {
        let name: String
        let value: String
    }

    static let fields = [
        Field(name: "Clash Profile Link", value: profile),
        Field(name: "Remark", value: profileName),
    ]
}

/// What Ghost still needs to reach its own iPhone.
enum TunnelState: Equatable {
    case notInstalled
    case notAdded
    case off
    /// A VPN of a different app is on.
    case otherVPN
    /// The VPN of Clash Mi is on, but the iPhone does not answer: a different
    /// profile is active there.
    case noAnswer
    case ready

    static func read(
        installed: Bool, added: Bool, probe: Loopback.Answer, vpn: Loopback.VPN
    ) -> TunnelState {
        // A refusal can also come from a router. It counts only with Clash Mi on:
        // then the iPhone answered, and the core looks for the correct port.
        if probe == .open || (probe == .refused && vpn == .clashMi) { return .ready }
        if !installed { return .notInstalled }
        if !added { return .notAdded }
        switch vpn {
        case .clashMi: return .noAnswer
        case .other: return .otherVPN
        case .none: return .off
        }
    }

    /// One short line for the setup step.
    var note: String? {
        switch self {
        case .off: "The VPN is off."
        case .otherVPN: "Turn off your other VPN."
        case .noAnswer: "A different profile is on."
        case .notInstalled, .notAdded, .ready: nil
        }
    }
}

@MainActor
@Observable
final class ClashTunnel: LocalTunnel {
    static let addedKey = "clashProfileAdded"
    static let doneKey = "clashTunnelWorked"
    /// Checks before the app gives up: after the link opens, and after the person comes back.
    static let checksAway = 20
    static let checksBack = 6

    /// The functions of iOS. The tests replace them.
    struct System {
        var installed: @MainActor () -> Bool = { UIApplication.shared.canOpenURL(ClashMi.connect) }
        var open: @MainActor (URL) async -> Bool = { await UIApplication.shared.open($0) }
        var active: @MainActor () -> Bool = { UIApplication.shared.applicationState == .active }
        var probe: @MainActor () async -> Loopback.Answer = { await Loopback.probe() }
        var vpn: @MainActor () -> Loopback.VPN = { Loopback.vpn() }
        var wait: @MainActor () async throws -> Void = { try await Task.sleep(for: .milliseconds(500)) }
    }

    /// The last result. `nil` before the first check.
    private(set) var state: TunnelState?
    private(set) var installed: Bool
    /// The person says that both values are in Clash Mi. The app cannot read Clash Mi.
    private(set) var added: Bool
    /// The setup steps for the VPN are complete.
    private(set) var done: Bool
    /// True from the tap until the VPN works or the app gives up.
    private(set) var waiting = false
    /// True after the app gave up. The step then shows what is missing.
    private(set) var failed = false

    private let system: System
    private let store: UserDefaults
    @ObservationIgnored private var wentAway = false
    @ObservationIgnored private var returns = 0
    @ObservationIgnored private var run = 0

    init(system: System = System(), store: UserDefaults = .standard) {
        self.system = system
        self.store = store
        installed = system.installed()
        added = store.bool(forKey: Self.addedKey)
        done = store.bool(forKey: Self.doneKey)
    }

    @discardableResult
    func check() async -> TunnelState {
        let probe = await system.probe()
        readInstalled()
        let result = TunnelState.read(
            installed: installed, added: added, probe: probe, vpn: system.vpn())
        state = result
        return result
    }

    /// Makes sure that the VPN works. If it is off, opens Clash Mi, which turns it
    /// on, and continues when the person comes back.
    func start() async throws {
        // A new start replaces the one that still waits.
        run += 1
        let run = run
        waiting = true
        failed = false
        do {
            try await reach(run: run)
            if run == self.run { waiting = false }
        } catch {
            if run == self.run {
                waiting = false
                failed = true
            }
            throw LinkError(code: "vpn")
        }
    }

    private func reach(run: Int) async throws {
        if await check() == .ready { return }
        guard installed, await system.open(ClashMi.connect) else { throw LinkError(code: "vpn") }

        // The loop counts checks, not seconds: iOS stops the app while the person
        // is in Clash Mi.
        var left = Self.checksAway
        var seen = returns
        while left > 0 {
            try await system.wait()
            guard run == self.run else { break }
            if returns != seen {
                seen = returns
                left = Self.checksBack
            }
            guard system.active() else { continue }
            if await check() == .ready { return }
            left -= 1
        }
        throw LinkError(code: "vpn")
    }

    /// One short line for the VPN step.
    var note: String {
        if !waiting, failed || state == .otherVPN, let note = state?.note { return note }
        return "Any other VPN must be off."
    }

    func openStore() async { _ = await system.open(ClashMi.store) }

    func openForm() async { _ = await system.open(ClashMi.form) }

    /// The person pasted both values. Coming back is not enough: the person comes
    /// back in between to copy the second value.
    func confirmProfile() { setAdded(true) }

    /// The person wants to add the profile again.
    func forgetProfile() {
        setAdded(false)
        failed = false
    }

    func appWentAway() { wentAway = true }

    /// The person came back to the app.
    func appCameBack() {
        guard wentAway else { return }
        wentAway = false
        returns += 1
        readInstalled()
    }

    /// The steps end after the green check.
    func finish() {
        done = true
        store.set(true, forKey: Self.doneKey)
    }

    /// Connect failed because of the VPN: show the step that is missing.
    func reopen() {
        done = false
        store.set(false, forKey: Self.doneKey)
    }

    private func readInstalled() {
        installed = system.installed()
        // Clash Mi loses its profiles when the person removes it.
        if !installed, added { setAdded(false) }
    }

    private func setAdded(_ value: Bool) {
        added = value
        store.set(value, forKey: Self.addedKey)
    }
}
