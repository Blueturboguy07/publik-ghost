import SwiftUI

/// What the iPhone needs before the app can set a location. The app opens on the
/// map. The steps show when the person taps Connect and the iPhone is not ready.
enum SetupStep: Equatable {
    case update
    case getClashMi
    case addProfile
    case turnOnVPN
    case developerMode
    case pair

    var title: String {
        switch self {
        case .update: "Update to iOS 27"
        case .getClashMi: "Download Clash Mi"
        case .addProfile: "Copy these 2 into Clash Mi"
        case .turnOnVPN: "Turn on the VPN"
        case .developerMode: "Turn on Developer Mode"
        case .pair: "Pair this iPhone"
        }
    }

    /// The steps for the local VPN. The app can check them.
    var isTunnel: Bool { [.getClashMi, .addProfile, .turnOnVPN].contains(self) }

    /// What to do, in order. The last line of a step in a different app says to come back.
    var lines: [String] {
        switch self {
        case .getClashMi:
            [
                "Download this free app.",
                "Open it. Tap **Accept & Continue**, then **Done**.",
                "**COME BACK HERE.**",
            ]
        case .addProfile:
            [
                "Copy the link. Tap **Open Clash Mi** and paste it into **\(ClashMi.fields[0].name)**.",
                "**COME BACK HERE.** Copy **\(ClashMi.profileName)** and paste it into **\(ClashMi.fields[1].name)**.",
                "In Clash Mi, tap **✓** at the top right, then **OK**.",
                "**COME BACK HERE** and tap **I pasted both**.",
            ]
        case .update, .turnOnVPN, .developerMode, .pair: []
        }
    }

    /// Where to go in the Settings app, or what to tap in Clash Mi. The steps with
    /// `lines` have no path.
    var path: [String] {
        switch self {
        case .update: ["Settings", "General", "Software Update"]
        case .getClashMi, .addProfile: []
        case .turnOnVPN: ["Clash Mi", "Allow", Pairing.hostName]
        case .developerMode, .pair: ["Settings", "Privacy & Security", "Developer Mode"]
        }
    }

    /// The screens the animation shows, in order. `addProfile` has the two values
    /// instead. The names in Clash Mi come from its English version 1.0.34.
    var pages: [GuidePage] {
        switch self {
        case .update:
            [
                GuidePage(title: "Settings", symbol: "gear", tint: .gray, row: "General"),
                GuidePage(
                    title: "General", symbol: "gear.badge", tint: .gray, row: "Software Update"),
                GuidePage(
                    title: "Software Update", symbol: "arrow.down.circle.fill", tint: Theme.blue,
                    row: "iOS 27", action: .button("Update Now", done: "Updating…")),
            ]
        case .getClashMi:
            [
                GuidePage(
                    title: "App Store", symbol: "network", tint: Theme.blue, row: "Clash Mi",
                    action: .button("Get", done: "Open"), look: .store)
            ]
        case .addProfile: []
        case .turnOnVPN:
            [
                GuidePage(
                    title: "Clash Mi", symbol: "", tint: Theme.blue, row: "Disconnected",
                    action: .toggle, look: .home),
                GuidePage(
                    title: "“Clash Mi” Would Like to Add VPN Configurations", symbol: "",
                    tint: Theme.blue, row: "", action: .button("Allow", done: "Allow"),
                    look: .alert(other: "Don’t Allow"), main: true),
                GuidePage(
                    title: "Clash Mi", symbol: "", tint: Theme.blue, row: "Connected",
                    look: .back(to: Pairing.hostName)),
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
                    row: Pairing.hostName, action: .button("Pair", done: "Pairing…")),
            ]
        }
    }
}

extension GuidePage {
    /// The VPN of Clash Mi is on, but with a different profile.
    static let selectProfile = [
        GuidePage(title: "Clash Mi", symbol: "", tint: Theme.blue, row: "Connected", look: .profiles),
        GuidePage(title: "My Profiles", symbol: "doc.fill", tint: Theme.blue, row: ClashMi.profileName, main: true),
    ]
}

@MainActor
@Observable
final class Setup {
    static let confirmedKey = "developerModeConfirmed"

    private let systemVersion: Int
    private let store: UserDefaults
    private(set) var developerModeConfirmed: Bool
    private(set) var paired: Bool
    /// True while the steps show in front of the map.
    private(set) var isShown = false
    private let pairingPath: String
    let tunnel: ClashTunnel

    /// `paired: nil` reads the answer from the pairing file.
    init(
        tunnel: ClashTunnel,
        systemVersion: Int = ProcessInfo.processInfo.operatingSystemVersion.majorVersion,
        store: UserDefaults = .standard,
        paired: Bool? = nil,
        pairingPath: String = GhostModel.defaultPairingPath
    ) {
        self.tunnel = tunnel
        self.pairingPath = pairingPath
        self.paired = paired ?? FileManager.default.fileExists(atPath: pairingPath)
        self.systemVersion = systemVersion
        self.store = store
        developerModeConfirmed = store.bool(forKey: Self.confirmedKey)
    }

    /// The step to show now. `nil` when the iPhone is ready.
    var step: SetupStep? {
        if systemVersion < GhostModel.minimumSystemVersion { return .update }
        if !tunnel.done {
            if !tunnel.installed { return .getClashMi }
            return tunnel.added ? .turnOnVPN : .addProfile
        }
        if !developerModeConfirmed { return .developerMode }
        if !paired { return .pair }
        return nil
    }

    /// The person tapped Connect. True when the iPhone is ready. If it is not
    /// ready, the steps show in front of the map.
    func readyToConnect() -> Bool {
        if step == nil { return true }
        isShown = true
        return false
    }

    /// The person closed the steps, or the last step is complete.
    func close() {
        isShown = false
    }

    /// The app cannot read the Developer Mode switch, so the person confirms it.
    func confirmDeveloperMode() {
        developerModeConfirmed = true
        store.set(true, forKey: Self.confirmedKey)
    }

    func pairingDone() {
        paired = true
    }

    /// The iPhone refused the saved pairing, or the person wants to pair again: remove it and show the step again.
    func pairingIsInvalid() {
        try? FileManager.default.removeItem(atPath: pairingPath)
        paired = false
        isShown = true
    }

    /// Clash Mi did not turn the VPN on: show the step that is missing.
    func tunnelIsOff() {
        tunnel.reopen()
        isShown = true
    }

    /// The core reported that Developer Mode is off: show the step again.
    func developerModeIsOff() {
        developerModeConfirmed = false
        store.set(false, forKey: Self.confirmedKey)
        isShown = true
    }
}

struct SetupScreen: View {
    let step: SetupStep
    let setup: Setup
    var pairing: Pairing?
    @Environment(\.openURL) private var openURL
    /// The step does not fit on the screen: the buttons stay at the bottom, and the text scrolls behind them.
    @State private var isTall = false

    private var tunnel: ClashTunnel { setup.tunnel }
    /// The VPN works. The green check shows, then the next step comes.
    private var tunnelWorks: Bool { step.isTunnel && tunnel.state == .ready }

    private var otherProfile: Bool {
        step == .turnOnVPN && tunnel.failed && tunnel.state == .noAnswer
    }

    private var instructions: [String] {
        if otherProfile { return ["Clash Mi", "My Profiles", ClashMi.profileName] }
        return step.lines.isEmpty ? step.path : step.lines
    }

    var body: some View {
        Form {
            Section {
                Text(tunnelWorks ? "The VPN works" : step.title)
                    .font(.title.bold())
                    .accessibilityAddTraits(.isHeader)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
            }
            if tunnelWorks {
                GuideDone().frame(maxWidth: .infinity).listRowBackground(Color.clear)
            } else {
                if step == .addProfile { CopyFields(fields: ClashMi.fields) }
                Section {
                    ForEach(Array(instructions.enumerated()), id: \.offset) { index, line in
                        Label { Text(LocalizedStringKey(line)) } icon: { Image(systemName: "\(index + 1).circle") }
                    }
                    if !step.pages.isEmpty {
                        DisclosureGroup("Show walkthrough") {
                            SettingsGuide(pages: otherProfile ? GuidePage.selectProfile : step.pages)
                                .id(otherProfile ? "profile" : step.title)
                                .frame(maxWidth: .infinity)
                        }
                    }
                } footer: {
                    if let hint { Text(hint) }
                }
                if step == .pair { Section("Pairing") { pairingStatus } }
                if !isTall {
                    Section {
                        buttons.listRowBackground(Color.clear).listRowInsets(EdgeInsets())
                    }
                }
            }
        }
        // All of the longest step, with its last button, must fit on one screen of 6.1 inches.
        .listSectionSpacing(.compact)
        .modifier(TallStep(isTall: $isTall))
        .safeAreaInset(edge: .top, spacing: 0) { Color.clear.frame(height: 52) }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if isTall, !tunnelWorks {
                buttons
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(Color(.systemGroupedBackground))
            }
        }
        .animation(.snappy, value: tunnelWorks)
        .task(id: step) {
            if step.isTunnel, !tunnel.waiting { await tunnel.check() }
            guard step == .pair, let pairing else { return }
            pairing.start()
        }
        .task(id: tunnelWorks) {
            guard tunnelWorks, Demo.guidePage == nil, (try? await Task.sleep(for: .seconds(1.4))) != nil else { return }
            tunnel.finish()
        }
        .onChange(of: pairing?.state) { _, state in
            if state == .done { setup.pairingDone() }
        }
        .onChange(of: tunnel.failed) { _, failed in
            if failed { PublikReport.message(tunnel.note) }
        }
        .onDisappear { if step == .pair { pairing?.stop() } }
    }

    private var hint: String? {
        switch step {
        case .turnOnVPN: tunnel.note
        case .addProfile: "First time? Tap Accept & Continue, then Done."
        default: nil
        }
    }

    private var buttons: some View {
        VStack(spacing: 10) {
            Button {
                switch step {
                case .getClashMi: Task { await tunnel.openStore() }
                case .addProfile: Task { await tunnel.openForm() }
                case .turnOnVPN: Task { try? await tunnel.start() }
                case .update, .developerMode, .pair:
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                }
            } label: {
                if step == .turnOnVPN, tunnel.waiting {
                    ProgressView().tint(.white).accessibilityLabel("Waiting for the VPN")
                } else {
                    Text(buttonTitle)
                }
            }
            .buttonStyle(GhostButton())
            .disabled(step == .turnOnVPN && tunnel.waiting)
            if step == .addProfile {
                secondButton("I pasted both") { tunnel.confirmProfile() }
            }
            if step == .developerMode {
                secondButton("Developer Mode is on") { setup.confirmDeveloperMode() }
            }
            if step == .turnOnVPN, tunnel.failed, !tunnel.waiting {
                secondButton("Add the settings again") { tunnel.forgetProfile() }
            }
        }
    }

    private var buttonTitle: String {
        switch step {
        case .getClashMi: "Open App Store"
        case .addProfile: "Open Clash Mi"
        case .turnOnVPN: tunnel.failed ? "Try again" : "Turn on"
        case .update, .developerMode, .pair: "Open Settings"
        }
    }

    private func secondButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .buttonStyle(.borderless)
            .font(.headline)
            .frame(maxWidth: .infinity, minHeight: 50)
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

/// Finds out if a step, with its buttons, is taller than the screen: small iPhones, large text, an open walkthrough.
private struct TallStep: ViewModifier {
    @Binding var isTall: Bool

    func body(content: Content) -> some View {
        // iOS 17 shows only the short step "Update to iOS 27".
        if #available(iOS 18, *) {
            content.onScrollGeometryChange(for: [CGFloat].self) {
                [$0.contentSize.height, $0.containerSize.height - $0.contentInsets.top, $0.contentInsets.bottom]
            } action: { _, size in
                let (text, room, bottom) = (size[0], size[1], size[2])
                if !isTall {
                    isTall = text > room
                } else if bottom > 60 {
                    // The buttons are at the bottom. They go back only when there is enough room for
                    // them and for the space around them. If not, they jump up and down for ever.
                    isTall = text + bottom + 40 > room
                }
            }
        } else {
            content
        }
    }
}

/// The values for Clash Mi, each with its own Copy button.
private struct CopyFields: View {
    let fields: [ClashMi.Field]
    /// The clipboard holds one value, so only the last one has the check mark.
    @State private var copied: String?
    @Environment(\.dynamicTypeSize) private var textSize

    /// With very large text, the button is below the value: beside it, "Copy" does not fit.
    private var row: AnyLayout {
        textSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12)) : AnyLayout(HStackLayout(spacing: 12))
    }

    var body: some View {
        Section {
            ForEach(fields, id: \.name) { field in
                row {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(field.name)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Text(field.value)
                            .font(.body.weight(.semibold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.6)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Button {
                        UIPasteboard.general.string = field.value
                        copied = field.name
                    } label: {
                        Text(copied == field.name ? "Copied" : "Copy")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .frame(minWidth: 76, minHeight: 44)
                            .background(copied == field.name ? Theme.green : Theme.blue, in: .capsule)
                    }
                    // In a form, a plain style keeps the tap on the button and not on the row.
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(copied == field.name ? "Copied" : "Copy") \(field.name)")
                }
                .padding(.vertical, 4)
            }
        }
        .animation(.snappy(duration: 0.2), value: copied)
    }
}
