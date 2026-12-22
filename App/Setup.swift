import SwiftUI

/// What the iPhone needs before the app can work. The app shows nothing else
/// until each step is complete.
enum SetupStep: Equatable {
    case update
    case developerMode
    case pair
    case wireGuard

    var title: String {
        switch self {
        case .update: "Update to iOS 27"
        case .developerMode: "Turn on Developer Mode"
        case .pair: "Pair this iPhone"
        case .wireGuard: "Turn on WireGuard"
        }
    }

    /// Where to go in the Settings app, or in WireGuard.
    var path: [String] {
        switch self {
        case .update: ["Settings", "General", "Software Update"]
        case .developerMode, .pair: ["Settings", "Privacy & Security", "Developer Mode"]
        case .wireGuard: ["WireGuard", "publik-ghost"]
        }
    }

    /// The Settings screens the animation shows, in order.
    var pages: [GuidePage] {
        switch self {
        case .update:
            [
                GuidePage(title: "Settings", symbol: "gear", tint: .gray, row: "General"),
                GuidePage(
                    title: "General", symbol: "gear.badge", tint: .gray, row: "Software Update"),
                GuidePage(
                    title: "Software Update", symbol: "arrow.down.circle.fill", tint: Theme.blue,
                    row: "iOS 27", action: .button("Update Now")),
            ]
        case .developerMode:
            [
                GuidePage(
                    title: "Settings", symbol: "hand.raised.fill", tint: Theme.blue,
                    row: "Privacy & Security"),
                GuidePage(
                    title: "Privacy & Security", symbol: "hammer.fill", tint: .gray,
                    row: "Developer Mode"),
                GuidePage(
                    title: "Developer Mode", symbol: "hammer.fill", tint: .gray,
                    row: "Developer Mode", action: .toggle),
            ]
        case .pair:
            [
                GuidePage(
                    title: "Settings", symbol: "hand.raised.fill", tint: Theme.blue,
                    row: "Privacy & Security"),
                GuidePage(
                    title: "Privacy & Security", symbol: "hammer.fill", tint: .gray,
                    row: "Developer Mode"),
                GuidePage(
                    title: "Developer Mode", symbol: "iphone", tint: Theme.blue,
                    row: Pairing.hostName, action: .button("Pair")),
            ]
        case .wireGuard:
            [
                GuidePage(
                    title: "WireGuard", symbol: "network", tint: Theme.blue,
                    row: "publik-ghost", action: .toggle)
            ]
        }
    }
}

@MainActor
@Observable
final class Setup {
    static let confirmedKey = "developerModeConfirmed"
    static let wireGuardKey = "wireGuardWasOn"

    private let systemVersion: Int
    private let store: UserDefaults
    private(set) var developerModeConfirmed: Bool
    private(set) var paired: Bool
    /// True for an install with its own tunnel, and after WireGuard was on one time.
    private(set) var hasTunnel: Bool
    private let pairingPath: String

    /// `paired: nil` reads the answer from the pairing file.
    init(
        systemVersion: Int = ProcessInfo.processInfo.operatingSystemVersion.majorVersion,
        store: UserDefaults = .standard,
        paired: Bool? = nil,
        pairingPath: String = GhostModel.defaultPairingPath,
        ownTunnel: Bool = SystemTunnel.isPermitted
    ) {
        self.pairingPath = pairingPath
        self.paired = paired ?? FileManager.default.fileExists(atPath: pairingPath)
        self.systemVersion = systemVersion
        self.store = store
        developerModeConfirmed = store.bool(forKey: Self.confirmedKey)
        hasTunnel = ownTunnel || store.bool(forKey: Self.wireGuardKey)
    }

    /// The step to show now. `nil` when the iPhone is ready.
    var step: SetupStep? {
        if systemVersion < GhostModel.minimumSystemVersion { return .update }
        if !developerModeConfirmed { return .developerMode }
        if !paired { return .pair }
        if !hasTunnel { return .wireGuard }
        return nil
    }

    /// The app cannot read the Developer Mode switch, so the person confirms it.
    func confirmDeveloperMode() {
        developerModeConfirmed = true
        store.set(true, forKey: Self.confirmedKey)
    }

    func wireGuardIsOn() {
        hasTunnel = true
        store.set(true, forKey: Self.wireGuardKey)
    }

    func pairingDone() {
        paired = true
    }

    /// The iPhone refused the saved pairing: remove it and show the step again.
    func pairingIsInvalid() {
        try? FileManager.default.removeItem(atPath: pairingPath)
        paired = false
    }

    /// The core reported that Developer Mode is off: show the step again.
    func developerModeIsOff() {
        developerModeConfirmed = false
        store.set(false, forKey: Self.confirmedKey)
    }
}

struct SetupScreen: View {
    let step: SetupStep
    let setup: Setup
    var pairing: Pairing?
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 24)
            SettingsGuide(pages: step.pages)
                .id(step)
            Spacer(minLength: 24)
            VStack(spacing: 10) {
                Text(step.title)
                    .font(.title.bold())
                    .multilineTextAlignment(.center)
                PathLine(path: step.path)
                if step == .pair { pairingStatus }
            }
            .padding(.bottom, 28)
            VStack(spacing: 10) {
                if step == .wireGuard {
                    if let file = try? WireGuardTunnel.file() {
                        ShareLink("Add to WireGuard", item: file).buttonStyle(GhostButton())
                    }
                    Button("Get WireGuard") { openURL(WireGuardTunnel.appStore) }
                        .font(.headline)
                        .frame(maxWidth: .infinity, minHeight: 50)
                } else {
                    Button("Open Settings") {
                        if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                    }
                    .buttonStyle(GhostButton())
                }
                if step == .developerMode {
                    Button("It is on") { setup.confirmDeveloperMode() }
                        .font(.headline)
                        .frame(maxWidth: .infinity, minHeight: 50)
                }
            }
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemGroupedBackground))
        .task(id: step) {
            if step == .pair { pairing?.start() }
            // The person turns the tunnel on in WireGuard and comes back.
            while step == .wireGuard, !Task.isCancelled {
                if WireGuardTunnel.isOn { return setup.wireGuardIsOn() }
                try? await Task.sleep(for: .seconds(1))
            }
        }
        .onChange(of: pairing?.state) { _, state in
            if state == .done { setup.pairingDone() }
        }
        .onDisappear { if step == .pair { pairing?.stop() } }
    }

    /// The code that Settings asks for, and the reason of a failed attempt.
    @ViewBuilder
    private var pairingStatus: some View {
        if case .code(let code) = pairing?.state {
            Text(code)
                .font(.system(size: 44, weight: .bold, design: .monospaced))
                .kerning(6)
                .padding(.top, 8)
                .accessibilityLabel("Code \(code.map(String.init).joined(separator: " "))")
        } else {
            Text("Tap \(Pairing.hostName) there.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        if let note = pairing?.note {
            Text(note)
                .font(.caption2.monospaced())
                .foregroundStyle(.tertiary)
                .multilineTextAlignment(.center)
                .lineLimit(3)
        }
    }
}

/// "Settings › General › Software Update"
private struct PathLine: View {
    let path: [String]

    var body: some View {
        HStack(spacing: 6) {
            ForEach(Array(path.enumerated()), id: \.offset) { index, name in
                if index > 0 {
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.tertiary)
                }
                Text(name)
                    .fontWeight(index == path.count - 1 ? .semibold : .regular)
                    .foregroundStyle(index == path.count - 1 ? .primary : .secondary)
            }
        }
        .font(.subheadline)
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(path.joined(separator: ", then "))
    }
}
