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
                } else if let step = setup.step {
                    SetupScreen(step: step, setup: setup, pairing: pairing)
                        .overlay(alignment: .topTrailing) {
                            if !Demo.isOn { AccountButton(model: gate).padding(.trailing, 16) }
                        }
                        .transition(.opacity)
                } else {
                    MapScreen(model: model, account: Demo.isOn ? nil : gate)
                        .transition(.opacity)
                }
            }
            .animation(.smooth, value: setup.step)
            .animation(.smooth, value: gate.showsWall)
            .tint(Theme.blue)
            .onChange(of: model.developerModeIsOff) { _, off in
                if off { setup.developerModeIsOff() }
            }
            .onChange(of: model.pairingIsInvalid) { _, invalid in
                if invalid { setup.pairingIsInvalid() }
            }
        }
    }
}

enum Theme {
    static let blue = Color(red: 0x08 / 255, green: 0x7B / 255, blue: 0xFF / 255)
    static let green = Color(red: 0x2D / 255, green: 0xAF / 255, blue: 0x50 / 255)
    static let radius: CGFloat = 24
}
