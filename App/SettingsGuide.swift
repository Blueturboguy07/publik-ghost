import SwiftUI

/// One screen in the animation: its title and the one thing to tap.
struct GuidePage: Equatable {
    enum Action: Equatable {
        case open
        case toggle
        case button(String, done: String)
    }

    enum Look: Equatable {
        /// A list in Settings.
        case settings
        /// An app page in the App Store.
        case store
        /// "Add Profile Link" in Clash Mi. The button is the check mark at the top.
        case form
        /// The first screen of Clash Mi.
        case home
        /// The first screen of Clash Mi with the VPN on. The target is My Profiles.
        case profiles
        /// The first screen of Clash Mi with the link back to this app.
        case back(to: String)
        /// A message with one or two buttons.
        case alert(other: String?)
    }

    let title: String
    let symbol: String
    let tint: Color
    let row: String
    var action: Action = .open
    var look: Look = .settings
    /// The screen that shows when the animation cannot move.
    var main = false
}

/// A small drawing of an iPhone app that taps through `pages` in a loop.
struct SettingsGuide: View {
    let pages: [GuidePage]

    @State private var index = 0
    @State private var pressed = false
    @State private var done = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            screen(pages[index])
                .id(index)
                .transition(
                    .asymmetric(
                        insertion: .move(edge: .trailing).combined(with: .opacity),
                        removal: .move(edge: .leading).combined(with: .opacity)))
        }
        .frame(maxWidth: 300)
        .frame(height: 300)
        .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 34))
        .clipShape(.rect(cornerRadius: 34))
        .overlay {
            RoundedRectangle(cornerRadius: 34).strokeBorder(.primary.opacity(0.08), lineWidth: 1)
        }
        .shadow(color: .black.opacity(0.12), radius: 24, y: 12)
        .accessibilityHidden(true)
        .task(id: reduceMotion) { await play() }
    }

    @ViewBuilder
    private func screen(_ page: GuidePage) -> some View {
        switch page.look {
        case .settings: self.page(page)
        case .store: store(page)
        case .form: form(page)
        case .home: home(page, back: nil)
        case .profiles: home(page, back: nil, profiles: true)
        case .back(let app): home(page, back: app)
        case .alert(let other): alert(page, other: other)
        }
    }

    private func store(_ page: GuidePage) -> some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 14) {
                Image(systemName: page.symbol)
                    .font(.system(size: 34, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 76, height: 76)
                    .background(page.tint, in: .rect(cornerRadius: 18))
                VStack(alignment: .leading, spacing: 8) {
                    Text(page.row).font(.title3.bold())
                    trailing(page.action).overlay { touch(on: .white) }
                }
                Spacer(minLength: 0)
            }
            HStack(spacing: 12) {
                ForEach(0..<3, id: \.self) { _ in
                    RoundedRectangle(cornerRadius: 14).fill(.primary.opacity(0.07))
                }
            }
            .frame(height: 130)
        }
        .padding(20)
    }

    private func form(_ page: GuidePage) -> some View {
        VStack(spacing: 18) {
            HStack {
                Image(systemName: "chevron.left").foregroundStyle(.secondary)
                Spacer()
                Text(page.title).font(.headline)
                Spacer()
                Image(systemName: page.symbol)
                    .foregroundStyle(done ? Theme.green : .primary)
                    .overlay { touch }
            }
            .font(.title3.weight(.semibold))
            .padding(.top, 28)
            VStack(alignment: .leading, spacing: 14) {
                field(ClashMi.profile.replacingOccurrences(of: "https://", with: ""))
                field(page.row)
                Capsule().fill(.primary.opacity(0.08)).frame(width: 120, height: 10)
                Capsule().fill(.primary.opacity(0.08)).frame(width: 90, height: 10)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(.tertiarySystemGroupedBackground), in: .rect(cornerRadius: 16))
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 18)
    }

    private func field(_ text: String) -> some View {
        Text(text)
            .font(.footnote)
            .lineLimit(1)
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
            .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(.primary.opacity(0.15)) }
    }

    private func home(_ page: GuidePage, back: String?, profiles: Bool = false) -> some View {
        let connected = back != nil || profiles || done
        return VStack(spacing: 14) {
            HStack(spacing: 4) {
                if let back {
                    Image(systemName: "arrowtriangle.left.fill").font(.system(size: 9))
                    Text(back).font(.footnote.weight(.medium))
                }
                Spacer()
            }
            .frame(height: 18)
            .padding(.top, 20)
            .overlay(alignment: .leading) { if back != nil { touch.padding(.leading, 30).padding(.top, 20) } }
            Text(page.title).font(.headline)
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Circle().fill(connected ? Theme.green : .gray).frame(width: 9, height: 9)
                    Text(connected ? "Connected" : page.row).font(.body.weight(.medium))
                    Spacer()
                    toggle(on: connected).overlay { if back == nil, !profiles { touch } }
                }
                .frame(height: 54)
                Rectangle().fill(.primary.opacity(0.07)).frame(height: 1)
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("My Profiles").font(.subheadline)
                        Text(profiles ? "Other profile" : ClashMi.profileName).font(.footnote).foregroundStyle(Theme.blue)
                    }
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.bold)).foregroundStyle(.tertiary)
                }
                .frame(height: 62)
                .overlay { if profiles { touch } }
            }
            .padding(.horizontal, 14)
            .background(Color(.tertiarySystemGroupedBackground), in: .rect(cornerRadius: 16))
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 18)
    }

    private func alert(_ page: GuidePage, other: String?) -> some View {
        ZStack {
            Color.black.opacity(0.2)
            VStack(spacing: 18) {
                Text(page.title)
                    .font(.headline)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 10) {
                    if case .button(let label, _) = page.action {
                        alertButton(label, main: true).overlay { touch(on: .white) }
                    }
                    if let other { alertButton(other, main: false) }
                }
            }
            .padding(18)
            .frame(width: 250)
            .background(Color(.tertiarySystemBackground), in: .rect(cornerRadius: 26))
        }
    }

    private func alertButton(_ label: String, main: Bool) -> some View {
        Text(label)
            .font(.subheadline.weight(.semibold))
            .lineLimit(1)
            .foregroundStyle(main ? AnyShapeStyle(.white) : AnyShapeStyle(.secondary))
            .frame(maxWidth: .infinity, minHeight: 40)
            .background(main ? Theme.blue : Color.primary.opacity(0.08), in: .capsule)
    }

    private func toggle(on: Bool) -> some View {
        Capsule()
            .fill(on ? Theme.green : Color.primary.opacity(0.16))
            .frame(width: 46, height: 28)
            .overlay(alignment: on ? .trailing : .leading) {
                Circle().fill(.white).padding(2).shadow(color: .black.opacity(0.15), radius: 1, y: 1)
            }
    }

    private func page(_ page: GuidePage) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(page.title)
                .font(.title2.bold())
                .padding(.top, 26)
                .padding(.horizontal, 6)
            VStack(spacing: 0) {
                placeholder(width: 96)
                divider
                target(page)
                divider
                placeholder(width: 132)
                divider
                placeholder(width: 74)
            }
            .background(Color(.tertiarySystemGroupedBackground), in: .rect(cornerRadius: 16))
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 18)
    }

    private var divider: some View {
        Rectangle().fill(.primary.opacity(0.07)).frame(height: 1).padding(.leading, 52)
    }

    private func placeholder(width: CGFloat) -> some View {
        HStack(spacing: 12) {
            RoundedRectangle(cornerRadius: 7).fill(.primary.opacity(0.08)).frame(width: 28, height: 28)
            Capsule().fill(.primary.opacity(0.08)).frame(width: width, height: 10)
            Spacer()
        }
        .padding(.horizontal, 12)
        .frame(height: 46)
    }

    private func target(_ page: GuidePage) -> some View {
        HStack(spacing: 12) {
            Image(systemName: page.symbol)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 28, height: 28)
                .background(page.tint, in: .rect(cornerRadius: 7))
            Text(page.row)
                .font(.body.weight(.medium))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Spacer(minLength: 4)
            trailing(page.action)
        }
        .padding(.horizontal, 12)
        .frame(height: 50)
        .background(Theme.blue.opacity(pressed ? 0.16 : 0))
        .overlay(alignment: .trailing) { touch.padding(.trailing, 22) }
    }

    @ViewBuilder
    private func trailing(_ action: GuidePage.Action) -> some View {
        switch action {
        case .open:
            Image(systemName: "chevron.right")
                .font(.footnote.weight(.bold))
                .foregroundStyle(.tertiary)
        case .toggle:
            toggle(on: done)
        case .button(let label, let doneLabel):
            Text(done ? doneLabel : label)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 10)
                .frame(height: 28)
                .background(done ? Theme.green : Theme.blue, in: .capsule)
        }
    }

    /// The finger: a soft dot that presses the row.
    private var touch: some View { touch(on: Theme.blue) }

    private func touch(on color: Color) -> some View {
        Circle()
            .fill(color.opacity(0.35))
            .frame(width: 34, height: 34)
            .overlay { Circle().strokeBorder(color.opacity(0.7), lineWidth: 1.5) }
            .scaleEffect(pressed ? 0.8 : 1.5)
            .opacity(pressed ? 1 : 0)
    }

    /// Taps each row in turn, then starts again. With Reduce Motion on, it
    /// shows the last screen in its final state and does not move.
    private func play() async {
        if let still = Demo.guidePage, pages.indices.contains(still) {
            index = still
            pressed = true
            return
        }
        if reduceMotion {
            let main = pages.firstIndex(where: \.main)
            index = main ?? pages.count - 1
            pressed = false
            done = main == nil
            return
        }
        while !Task.isCancelled {
            for next in pages.indices {
                withAnimation(.snappy(duration: 0.45)) {
                    index = next
                    done = false
                }
                guard await pause(0.9) else { return }
                withAnimation(.easeOut(duration: 0.25)) { pressed = true }
                guard await pause(0.35) else { return }
                if pages[next].action != .open {
                    withAnimation(.snappy(duration: 0.3)) { done = true }
                }
                withAnimation(.easeIn(duration: 0.25)) { pressed = false }
                guard await pause(pages[next].action == .open ? 0.3 : 1.8) else { return }
            }
        }
    }

    private func pause(_ seconds: Double) async -> Bool {
        (try? await Task.sleep(for: .seconds(seconds))) != nil
    }
}

/// Takes the place of the drawing when the VPN works.
struct GuideDone: View {
    var body: some View {
        Image(systemName: "checkmark.circle.fill")
            .font(.system(size: 120))
            .foregroundStyle(.white, Theme.green)
            .frame(height: 300)
            .transition(.scale(scale: 0.6).combined(with: .opacity))
            .accessibilityHidden(true)
    }
}
