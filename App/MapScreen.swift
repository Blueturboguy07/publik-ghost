import MapKit
import SwiftUI

struct MapScreen: View {
    @Bindable var model: GhostModel
    /// The publik account, for the Account button. nil in demo launches.
    var account: PublikGateModel?
    /// The setup steps stand in front of the map.
    var setupIsShown = false
    /// The person tapped Connect. The app decides: setup steps first, or connect.
    var connect: () -> Void
    /// The person wants to pair again after the connection broke.
    var pairAgain: () -> Void = {}
    @State private var search = PlaceSearch()
    @State private var camera: MapCameraPosition = Demo.camera
    @State private var center = Demo.center
    @FocusState private var searching: Bool
    /// The place that the question "Route path there?" is about.
    @State private var asking: CLLocationCoordinate2D?

    var body: some View {
        Map(position: $camera) {
            UserAnnotation()
            if let route = model.route {
                MapPolyline(coordinates: route.path.coordinates)
                    .stroke(Theme.blue, style: StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round))
                Annotation("", coordinate: route.point) { RouteDot() }
            }
        }
        .mapControlVisibility(.hidden)
        .onMapCameraChange(frequency: .continuous) {
            center = $0.region.center
            if let place = asking, !Self.near(place, center) { asking = nil }
        }
        .overlay { if model.route == nil { CenterPin(active: pinIsActive) } }
        .safeAreaInset(edge: .top) { searchBar }
        .safeAreaInset(edge: .bottom) { controls }
        .animation(.snappy, value: model.phase)
        .animation(.snappy, value: search.results)
        .animation(.snappy, value: asking)
        .animation(.snappy, value: model.route?.id)
        .animation(.snappy, value: pinIsActive)
        // "Found a bug? Have an idea?": one time, on a quiet map after the sign-in. Not in demo launches.
        .publikFeedbackStep(ready: account != nil && !setupIsShown && !searching && model.phase == .idle)
        .task {
            guard Demo.asks else { return }
            try? await Task.sleep(for: .seconds(1))
            if model.canRoute(to: center) { asking = center }
        }
        .onAppear {
            if let query = Demo.searchQuery {
                search.query = query
                searching = true
            }
        }
    }

    /// The pin is green when it is on the simulated location.
    private var pinIsActive: Bool {
        if case .active(let target) = model.phase { return Self.near(target, center) }
        return false
    }

    static func near(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Bool {
        CLLocation(latitude: a.latitude, longitude: a.longitude)
            .distance(from: CLLocation(latitude: b.latitude, longitude: b.longitude)) < 5
    }

    private var searchBar: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search", text: $search.query)
                    .focused($searching)
                    .submitLabel(.search)
                    .autocorrectionDisabled()
                    .onSubmit { if let first = search.results.first { go(to: first) } }
                if !search.query.isEmpty {
                    Button {
                        search.query = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary)
                    }
                    .accessibilityLabel("Clear search")
                }
            }
            .padding(.horizontal, 14)
            .frame(height: 48)
            .background(.regularMaterial, in: .capsule)
            ReportButton()
            if let account, !searching { AccountButton(model: account) }
            }

            if searching, !search.results.isEmpty {
                VStack(spacing: 0) {
                    ForEach(search.results, id: \.self) { result in
                        Button {
                            go(to: result)
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(result.title).foregroundStyle(.primary)
                                if !result.subtitle.isEmpty {
                                    Text(result.subtitle).font(.footnote).foregroundStyle(.secondary)
                                }
                            }
                            .lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        if result != search.results.last { Divider().padding(.leading, 16) }
                    }
                }
                .padding(.vertical, 6)
                .background(.regularMaterial, in: .rect(cornerRadius: Theme.radius))
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .shadow(color: .black.opacity(0.12), radius: 16, y: 4)
    }

    private func go(to result: MKLocalSearchCompletion) {
        searching = false
        Task {
            guard let place = await search.coordinate(of: result) else { return }
            search.query = ""
            withAnimation {
                camera = .region(
                    MKCoordinateRegion(center: place, latitudinalMeters: 1500, longitudinalMeters: 1500))
            }
        }
    }

    private var controls: some View {
        VStack(spacing: 12) {
            if let message = model.message {
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            if let detail = model.detail {
                Text(detail)
                    .font(.caption2.monospaced())
                    .foregroundStyle(.tertiary)
                    .multilineTextAlignment(.center)
                    .lineLimit(4)
                    .textSelection(.enabled)
            }
            if model.connectionDropped {
                Button("Pair again", action: pairAgain).font(.footnote.weight(.semibold))
            }
            if let route = model.route {
                routeControls(route)
            } else if let place = asking {
                question("Route path there?")
                HStack(spacing: 10) {
                    Button {
                        Task {
                            await model.startRoute(to: place)
                            asking = nil
                            showRoute()
                        }
                    } label: {
                        if model.planning { ProgressView().tint(.white) } else { Text("Route") }
                    }
                    .buttonStyle(GhostButton())
                    Button("Skip") {
                        asking = nil
                        Task { await model.setLocation(place) }
                    }
                    .buttonStyle(GhostButton(filled: false))
                    .frame(width: 96)
                }
                .disabled(model.busy)
            } else {
                if pinIsActive { question("Route somewhere new?") }
                HStack(spacing: 10) {
                    mainButton
                    if model.isActive {
                        Button("Stop") { Task { await model.stop() } }
                            .buttonStyle(GhostButton(filled: false))
                            .frame(width: 96)
                            .disabled(model.busy)
                            .transition(.move(edge: .trailing).combined(with: .opacity))
                    }
                }
            }
        }
        .padding(16)
        .background(.regularMaterial, in: .rect(cornerRadius: Theme.radius))
        .shadow(color: .black.opacity(0.12), radius: 16, y: 4)
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
    }

    private func question(_ text: String) -> some View {
        Text(text)
            .font(.headline)
            .frame(maxWidth: .infinity)
            .transition(.opacity)
    }

    /// Progress of the route, with Pause and Stop.
    @ViewBuilder
    private func routeControls(_ route: RouteProgress) -> some View {
        VStack(spacing: 8) {
            HStack {
                Text(route.summary).font(.headline).monospacedDigit()
                Spacer()
                Text(route.paused ? "Paused" : "45 mph").font(.subheadline).foregroundStyle(.secondary)
            }
            ProgressView(value: route.fraction).tint(Theme.blue)
        }
        HStack(spacing: 10) {
            Button(route.paused ? "Resume" : "Pause") {
                if route.paused { model.resumeRoute() } else { model.pauseRoute() }
            }
            .buttonStyle(GhostButton())
            Button("Stop") { Task { await model.stop() } }
                .buttonStyle(GhostButton(filled: false))
                .frame(width: 96)
                .disabled(model.busy)
        }
    }

    /// Moves the map so that the full route shows.
    private func showRoute() {
        guard let route = model.route else { return }
        let line = MKPolyline(coordinates: route.path.coordinates, count: route.path.coordinates.count)
        let rect = line.boundingMapRect
        withAnimation {
            camera = .rect(rect.insetBy(dx: -rect.width * 0.25 - 200, dy: -rect.height * 0.6 - 200))
        }
    }

    @ViewBuilder
    private var mainButton: some View {
        switch model.phase {
        case .idle:
            Button("Connect") { connect() }
                .buttonStyle(GhostButton())
        case .connecting:
            Button {
            } label: {
                ProgressView().tint(.white)
            }
            .buttonStyle(GhostButton())
            .disabled(true)
            .accessibilityLabel("Connecting")
        case .ready, .active:
            Button(pinIsActive ? "Location set" : "Set location") {
                let place = center
                if model.canRoute(to: place) {
                    asking = place
                } else {
                    Task { await model.setLocation(place) }
                }
            }
            .buttonStyle(GhostButton(color: pinIsActive ? Theme.green : Theme.blue))
            .disabled(model.busy || pinIsActive)
        }
    }
}

/// The pin stays at the screen center. The user moves the map below it.
private struct CenterPin: View {
    var active: Bool

    var body: some View {
        Image(systemName: "mappin")
            .font(.system(size: 38, weight: .semibold))
            .foregroundStyle(active ? Theme.green : Theme.blue)
            .shadow(color: .black.opacity(0.25), radius: 4, y: 2)
            .offset(y: -19)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// The simulated location on the route.
private struct RouteDot: View {
    var body: some View {
        Circle()
            .fill(Theme.blue)
            .frame(width: 18, height: 18)
            .overlay { Circle().strokeBorder(.white, lineWidth: 3) }
            .shadow(color: .black.opacity(0.25), radius: 3, y: 1)
            .accessibilityHidden(true)
    }
}

struct GhostButton: ButtonStyle {
    var filled = true
    var color = Theme.blue
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.semibold))
            .foregroundStyle(filled ? .white : .primary)
            .frame(maxWidth: .infinity)
            .frame(height: 52)
            .background(
                filled ? AnyShapeStyle(color) : AnyShapeStyle(.quaternary),
                in: .rect(cornerRadius: 16)
            )
            .opacity(configuration.isPressed ? 0.8 : 1)
            .opacity(enabled || color == Theme.green ? 1 : 0.6)
    }
}
