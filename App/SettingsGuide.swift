import SwiftUI

/// One Settings screen in the animation: its title and the one row to tap.
struct GuidePage: Equatable {
    enum Action: Equatable {
        case open
        case toggle
        case button(String)
    }

    let title: String
    let symbol: String
    let tint: Color
    let row: String
    var action: Action = .open
}

/// A small drawing of the Settings app that taps through `pages` in a loop.
struct SettingsGuide: View {
    let pages: [GuidePage]

    @State private var index = 0
    @State private var pressed = false
    @State private var done = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            page(pages[index])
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
            Capsule()
                .fill(done ? Theme.green : Color.primary.opacity(0.16))
                .frame(width: 46, height: 28)
                .overlay(alignment: done ? .trailing : .leading) {
                    Circle().fill(.white).padding(2).shadow(color: .black.opacity(0.15), radius: 1, y: 1)
                }
        case .button(let label):
            Text(done ? "Updating…" : label)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 10)
                .frame(height: 28)
                .background(done ? Theme.green : Theme.blue, in: .capsule)
        }
    }

    /// The finger: a soft dot that presses the row.
    private var touch: some View {
        Circle()
            .fill(Theme.blue.opacity(0.35))
            .frame(width: 34, height: 34)
            .overlay { Circle().strokeBorder(Theme.blue.opacity(0.7), lineWidth: 1.5) }
            .scaleEffect(pressed ? 0.8 : 1.5)
            .opacity(pressed ? 1 : 0)
    }

    /// Taps each row in turn, then starts again. With Reduce Motion on, it
    /// shows the last screen in its final state and does not move.
    private func play() async {
        if reduceMotion {
            index = pages.count - 1
            pressed = false
            done = true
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
