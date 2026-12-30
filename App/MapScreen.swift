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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    @State private var places = Places(defaults: Demo.isOn ? UserDefaults(suiteName: "ghost.demo")! : .standard)
    @State private var camera: MapCameraPosition = Demo.isOn ? Demo.camera : .userLocation(fallback: .automatic)
    @State private var showFeedback = !Demo.isOn && PublikReport.stepDue
    @State private var sendFeedback = false
    @State private var selected: Place? = Demo.selectedPlace
    @State private var zoom = 1000.0
    @State private var dragging: CLLocationCoordinate2D?
    @State private var expanded = false
    @State private var drops = 0
    @State private var sheetHeight: CGFloat = 84
    @State private var library = !Demo.isOn || ProcessInfo.processInfo.arguments.contains("idle")
    @AppStorage("mapMode") private var mapMode = "Explore"
    @State private var tracking = false
    @State private var access = CLLocationManager()
    @State private var accessIsOff = false
    /// The sheet with the search and the controls. It is not on the screen while the setup steps show.
    @State private var sheetIsShown = false

    private var style: MapStyle {
        switch mapMode {
        case "Satellite": .hybrid(elevation: .realistic)
        case "Driving": .standard(elevation: .realistic, showsTraffic: true)
        default: .standard(elevation: .realistic)
        }
    }

    static func near(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Bool {
        RoutePath.distance(a, b) < 5
    }

    private var active: CLLocationCoordinate2D? {
        if case .active(let point) = model.phase { return point }
        return nil
    }

    var body: some View {
        MapReader { proxy in
            Map(position: $camera, interactionModes: dragging == nil ? .all : []) {
                if !Demo.isOn { UserAnnotation() }
                if let route = model.route {
                    MapPolyline(coordinates: route.path.coordinates)
                        .stroke(Theme.blue, style: StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round))
                }
                if let active, model.route != nil || selected.map({ !Self.near($0.point, active) }) ?? true {
                    Annotation("Current simulation", coordinate: active) { Bearing(active: true) }
                }
                if let selected, model.route == nil {
                    Annotation("Selected location", coordinate: selected.point) {
                        Bearing(active: active.map { Self.near(selected.point, $0) } == true)
                            .accessibilityLabel("Selected location")
                            .opacity(dragging == nil ? 1 : 0.15)
                            .gesture(pinDrag(proxy, point: selected.point))
                    }.annotationTitles(.hidden)
                }
            }
            .mapStyle(style)
            .mapControlVisibility(.hidden)
            .onMapCameraChange { change in
                zoom = change.camera.distance
                if camera.positionedByUser { tracking = false }
            }
            .onTapGesture { position in
                guard !expanded, !model.busy, model.route == nil, dragging == nil,
                      let point = proxy.convert(position, from: .local) else { expanded = false; return }
                // A tap on the pin keeps the place and its name.
                if let selected, let pin = proxy.convert(selected.point, to: .local),
                   hypot(pin.x - position.x, pin.y - position.y) < 23 { return }
                select(Place(point), focus: false)
            }
            .overlay {
                if let dragging, let screen = proxy.convert(dragging, to: .local) {
                    Map(position: .constant(.camera(.init(centerCoordinate: dragging, distance: zoom / 18))),
                        interactionModes: [])
                        .mapControlVisibility(.hidden)
                        .frame(width: 114, height: 114)
                        .overlay { Image(systemName: "plus").font(.title2) }
                        .clipShape(.circle).overlay { Circle().stroke(.white, lineWidth: 3) }
                        .shadow(radius: 8).position(x: screen.x, y: max(64, screen.y - 88))
                        .allowsHitTesting(false)
                }
            }
            .overlay(alignment: .topTrailing) {
                ReportButton().padding(.horizontal, 16)
            }
            .overlay(alignment: .bottomTrailing) {
                VStack(spacing: 0) {
                    Menu {
                        Picker("Map Modes", selection: $mapMode) {
                            Label("Explore", systemImage: "map").tag("Explore")
                            Label("Driving", systemImage: "car").tag("Driving")
                            Label("Satellite", systemImage: "globe").tag("Satellite")
                        }
                    } label: {
                        Image(systemName: mapMode == "Explore" ? "map.fill" : mapMode == "Driving" ? "car.fill" : "globe")
                            .frame(width: 48, height: 48).contentShape(.rect)
                    }.accessibilityLabel("Map Modes")
                    Button {
                        switch access.authorizationStatus {
                        case .denied, .restricted: accessIsOff = true; return
                        case .notDetermined: access.requestWhenInUseAuthorization()
                        default: break
                        }
                        tracking = true
                        withAnimation(reduceMotion ? nil : .smooth) { camera = .userLocation(fallback: .automatic) }
                    } label: {
                        Image(systemName: tracking ? "location.fill" : "location")
                            .frame(width: 48, height: 48).contentShape(.rect)
                    }.accessibilityLabel("Center on my location")
                }
                .font(.system(size: 20, weight: .medium)).buttonStyle(.plain)
                .modifier(MapControlBackground())
                .padding(.trailing, 16).padding(.bottom, (library ? PlaceSheet.libraryHeight : sheetHeight) + 4)
                .animation(reduceMotion ? nil : .smooth, value: library)
            }
        }
        .ignoresSafeArea(.keyboard)
        .sensoryFeedback(.impact(weight: .light), trigger: drops)
        .onChange(of: model.route?.id, initial: true) { _, _ in
            guard let path = model.route?.path else { return }
            let rect = MKPolyline(coordinates: path.coordinates, count: path.coordinates.count).boundingMapRect
            withAnimation(reduceMotion ? nil : .smooth) {
                camera = .rect(rect.insetBy(dx: -rect.width * 0.25 - 200, dy: -rect.height * 0.6 - 200))
            }
        }
        // iOS stops a pin drag without a last call when the person leaves the app.
        .onChange(of: scenePhase) { _, phase in if phase != .active { dragging = nil } }
        .task(id: setupIsShown) {
            // The sheet comes and goes only when no page lies over it. If not, that page closes with it.
            while pageIsOpen {
                guard (try? await Task.sleep(for: .milliseconds(300))) != nil else { return }
            }
            sheetIsShown = !setupIsShown
            // A new sheet starts with no search, so it starts small.
            if setupIsShown { expanded = false }
        }
        .sheet(isPresented: .constant(sheetIsShown)) {
            PlaceSheet(model: model, account: account, connect: connect, pairAgain: pairAgain,
                       places: places, selected: $selected, expanded: $expanded,
                       height: $sheetHeight, library: $library, choose: { select($0, focus: true) })
                .interactiveDismissDisabled()
                .presentationBackgroundInteraction(.enabled)
                .presentationDragIndicator(.hidden)
                .alert("Location access is off", isPresented: $accessIsOff) {
                    Button("Open Settings") {
                        if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                    }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("Allow publik ghost to use your location in Settings. Then the map can show it.")
                }
                .fullScreenCover(isPresented: $showFeedback, onDismiss: {
                    if sendFeedback { PublikReport.present() }
                }) {
                    FeedbackStep { send in
                        sendFeedback = send
                        showFeedback = false
                    }
                }
        }
    }

    /// The person writes a bug report, looks at the account, or answers a question such as "Rename".
    private var pageIsOpen: Bool {
        if account?.accountIsOpen == true { return true }
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        var page = scenes.flatMap(\.windows).first(where: \.isKeyWindow)?.rootViewController
        while let next = page {
            if next is UIHostingController<ReportView> || next is UIAlertController { return true }
            page = next.presentedViewController
        }
        return false
    }

    private func select(_ place: Place, focus: Bool) {
        dragging = nil
        expanded = false
        library = false
        tracking = false
        drops += 1
        selected = places.match(place)
        if focus {
            withAnimation(reduceMotion ? nil : .smooth) {
                camera = .camera(.init(centerCoordinate: place.point, distance: 1250))
            }
        }
    }

    private func pinDrag(_ proxy: MapProxy, point: CLLocationCoordinate2D) -> some Gesture {
        DragGesture(minimumDistance: 4)
            .onChanged { drag in
                guard !model.busy, let start = proxy.convert(point, to: .local) else { return }
                dragging = proxy.convert(CGPoint(x: start.x + drag.translation.width,
                                                y: start.y + drag.translation.height), from: .local)
            }
            .onEnded { _ in
                if let dragging { select(Place(dragging), focus: false) }
            }
    }
}

private struct MapControlBackground: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26, *) {
            content.glassEffect(.regular, in: .capsule)
        } else {
            content.background(.regularMaterial, in: .capsule)
        }
    }
}

struct Bearing: View {
    let active: Bool
    var body: some View {
        ZStack {
            Circle().fill(Color(white: 0.15))
            Circle().strokeBorder(.white, lineWidth: 2)
            Image(systemName: "location.north.fill").font(.system(size: 19)).foregroundStyle(.white)
            Circle().fill(active ? Theme.blue : Color(white: 0.15)).frame(width: 7)
            if !active { Circle().fill(.white).frame(width: 3) }
            if active { Circle().stroke(Theme.blue, lineWidth: 3).padding(-3) }
        }
        .frame(width: 34, height: 34).shadow(color: .black.opacity(0.24), radius: 4, y: 2)
        .frame(width: 46, height: 46).contentShape(.circle)
    }
}

private extension Demo {
    static var selectedPlace: Place? {
        let arguments = ProcessInfo.processInfo.arguments
        guard isOn, asks || arguments.contains("ready") || arguments.contains("active") else { return nil }
        return Place(center, name: "Millennium Park", subtitle: "Chicago, IL")
    }
}

extension GhostModel {
    var working: Bool { busy || phase == .connecting }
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
