import SwiftUI

@main
struct GhostApp: App {
    /// "Report a Bug" in the menu of the app's icon.
    @UIApplicationDelegateAdaptor(PublikReportAppDelegate.self) private var publikReport
    @State private var tunnel: ClashTunnel
    @State private var model: GhostModel
    @State private var setup: Setup
    @State private var pairing = Pairing()
    @StateObject private var gate = PublikGateModel()
    @Environment(\.scenePhase) private var scenePhase

    init() {
        let tunnel = Demo.tunnel() ?? ClashTunnel()
        _tunnel = State(initialValue: tunnel)
        _model = State(initialValue: Demo.model() ?? GhostModel(tunnel: tunnel))
        _setup = State(initialValue: Demo.setup(tunnel: tunnel) ?? Setup(tunnel: tunnel))
        PublikReport.installKey = { Publik.readCredential()?.key }
        #if PUBLIK_TEST_HOOKS
            // A test build with a different publik sends its reports there too.
            if let url = URL(string: "\(Publik.origin)/api/report") { PublikReport.address = url }
        #endif
    }

    /// The name of the page that the person sees, for a bug report. It never has a place.
    private var page: String {
        if gate.showsWall, !Demo.isOn { return "Sign in" }
        if gate.accountIsOpen { return "Account" }
        if setup.isShown, let step = setup.step { return "Setup: \(step.title)" }
        return "Map"
    }

    var body: some Scene {
        WindowGroup {
            Group {
                if gate.showsWall, !Demo.isOn {
                    // Sign in with publik stands in front of the app until sign-in.
                    PublikGateView(model: gate)
                        .transition(.opacity)
                } else {
                    // The map comes first. The setup steps show in front of it
                    // when the person taps Connect and the iPhone is not ready.
                    ZStack {
                        MapScreen(
                            model: model, account: Demo.isOn ? nil : gate, setupIsShown: setup.isShown,
                            connect: { if setup.readyToConnect() { Task { await model.connect() } } },
                            pairAgain: { setup.pairingIsInvalid() }
                        )
                        .accessibilityHidden(setup.isShown)
                        if setup.isShown, let step = setup.step {
                            SetupScreen(step: step, setup: setup, pairing: pairing)
                                .overlay(alignment: .top) {
                                    HStack {
                                        CloseButton { setup.close() }
                                        Spacer()
                                        ReportButton()
                                        if !Demo.isOn { AccountButton(model: gate) }
                                    }
                                    .padding(.horizontal, 16)
                                }
                                .transition(.opacity)
                        }
                    }
                    .transition(.opacity)
                }
            }
            .animation(.smooth, value: setup.step)
            .animation(.smooth, value: setup.isShown)
            .animation(.smooth, value: gate.showsWall)
            .tint(Theme.blue)
            .onChange(of: page, initial: true) { _, page in PublikReport.page(page) }
            .onChange(of: setup.step) { _, step in
                // The last step is complete: go back to the map and connect.
                guard step == nil, setup.isShown else { return }
                setup.close()
                Task { await model.connect() }
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .background { tunnel.appWentAway() }
                guard phase == .active else { return }
                tunnel.appCameBack()
                // The person can turn the VPN on without the button.
                if setup.isShown, setup.step?.isTunnel == true, !tunnel.waiting {
                    Task { await tunnel.check() }
                }
            }
            .onChange(of: model.tunnelIsOff) { _, off in
                if off { setup.tunnelIsOff() }
            }
            .onChange(of: model.developerModeIsOff) { _, off in
                if off { setup.developerModeIsOff() }
            }
            .onChange(of: model.pairingIsInvalid) { _, invalid in
                if invalid { setup.pairingIsInvalid() }
            }
        }
    }
}

/// Closes the setup steps. The map is behind them.
/// `Color.secondary` is gray. In a button, `.secondary` is a dark blue, and nobody sees it in dark mode.
struct CloseButton: View {
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.body.weight(.semibold))
                .foregroundStyle(Color.secondary)
                .frame(width: 48, height: 48)
                .background(.regularMaterial, in: .circle)
        }
        .accessibilityLabel("Close")
    }
}

/// Opens the page "Report a Bug". It looks like Close and Account.
struct ReportButton: View {
    var body: some View {
        Button {
            PublikReport.present()
        } label: {
            Image(systemName: "ladybug")
                .foregroundStyle(Color.secondary)
                .frame(width: 48, height: 48)
                .background(.regularMaterial, in: .circle)
        }
        .accessibilityLabel("Report a Bug")
    }
}

enum Theme {
    static let blue = Color(red: 0x08 / 255, green: 0x7B / 255, blue: 0xFF / 255)
    static let green = Color(red: 0x2D / 255, green: 0xAF / 255, blue: 0x50 / 255)
    static let radius: CGFloat = 24
}
