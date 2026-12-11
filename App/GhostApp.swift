import SwiftUI

@main
struct GhostApp: App {
    @State private var model = Demo.model() ?? GhostModel()
    @State private var setup = Demo.setup() ?? Setup()
    @State private var pairing = Pairing()
    @StateObject private var gate = PublikGateModel()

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
                        MapScreen(model: model, account: Demo.isOn ? nil : gate) {
                            if setup.readyToConnect() { Task { await model.connect() } }
                        }
                        .accessibilityHidden(setup.isShown)
                        if setup.isShown, let step = setup.step {
                            SetupScreen(step: step, setup: setup, pairing: pairing)
                                .overlay(alignment: .top) {
                                    HStack {
                                        CloseButton { setup.close() }
                                        Spacer()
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
            .onChange(of: setup.step) { _, step in
                // The last step is complete: go back to the map and connect.
                guard step == nil, setup.isShown else { return }
                setup.close()
                Task { await model.connect() }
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
struct CloseButton: View {
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.body.weight(.semibold))
                .foregroundStyle(.secondary)
                .frame(width: 48, height: 48)
                .background(.regularMaterial, in: .circle)
        }
        .accessibilityLabel("Close")
    }
}

enum Theme {
    static let blue = Color(red: 0x08 / 255, green: 0x7B / 255, blue: 0xFF / 255)
    static let green = Color(red: 0x2D / 255, green: 0xAF / 255, blue: 0x50 / 255)
    static let radius: CGFloat = 24
}
