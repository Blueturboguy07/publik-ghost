import MapKit
import SwiftUI

struct PlaceSheet: View {
    let model: GhostModel
    let account: PublikGateModel?
    let connect: () -> Void
    let pairAgain: () -> Void
    let places: Places
    @Binding var selected: Place?
    @Binding var expanded: Bool
    @Binding var height: CGFloat
    @Binding var library: Bool
    let choose: (Place) -> Void
    @State private var search = PlaceSearch()
    @State private var dictation = PlaceDictation()
    @State private var started: Date?
    @State private var confirmed: Date?
    @State private var activePlace: Place?
    @State private var previous: Place?
    @State private var renaming: Place?
    @State private var name = ""
    @State private var request: Task<Void, Never>?
    @State private var details = false
    private enum Directory: String { case places = "Places", recents = "Recents" }
    private enum Addition { case role(Place.Role), favorite }
    @State private var adding: Addition?
    @State private var directory: Directory?
    @State private var confirmClear = false
    @FocusState private var focused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.dynamicTypeSize) private var size
    @Environment(\.colorScheme) private var colorScheme
    @State private var lastSearch = ""
    /// The height that the small sheet needs. The large sheet does not use it.
    @State private var needed: CGFloat = 84
    /// The person pressed Search before the answer came. The first result opens when it comes.
    @State private var submitted: String?
    @State private var accountIsShown = false

    private var pending: Place? {
        guard model.route == nil, let selected else { return nil }
        if case .active(let point) = model.phase, MapScreen.near(point, selected.point) { return nil }
        return selected
    }
    /// Also while the app connects: the first connection can take long.
    private var canSearch: Bool { model.route == nil && !model.busy }
    private var browsing: Bool { !model.isActive && pending == nil && canSearch }
    private var compact: PresentationDetent { .height(height) }
    static let libraryHeight: CGFloat = 359
    private var middle: PresentationDetent { .height(Self.libraryHeight) }
    private var detent: Binding<PresentationDetent> {
        Binding(get: { expanded ? .large : library && browsing ? middle : compact }, set: {
            library = $0 == middle
            expanded = $0 == .large
        })
    }

    private var content: some View {
        VStack(spacing: 0) {
            VStack(spacing: 10) {
                if model.isActive && !focused { session }
                if let directory, !focused {
                    HStack {
                        Text(directory.rawValue).font(.title2.bold())
                        Spacer()
                        if directory == .recents && !places.recent.isEmpty {
                            Button("Clear", role: .destructive) { confirmClear = true }
                        }
                        closeButton
                    }
                } else if !model.isActive || (expanded && canSearch) || pending != nil {
                    HStack(spacing: 8) {
                        if canSearch && (pending == nil || expanded) {
                            searchBox
                        } else if let place = selected {
                            pinTitle(place)
                        } else { Text("publik ghost").font(.headline); Spacer() }
                        if focused || adding != nil || !search.query.isEmpty {
                            if model.isActive && focused {
                                Button("Stop") { Task { await model.stop() } }.disabled(model.busy)
                            }
                            Button("Done") { closeSearch() }
                        } else if pending != nil && canSearch && !expanded {
                            menu
                            closeButton
                        } else if let account {
                            AccountButton(model: account) { accountIsShown = true }
                        }
                    }
                }
                if !focused && directory == nil {
                    notices
                    if model.phase == .idle {
                        Button("Connect", action: connect).buttonStyle(GhostButton())
                    } else if model.phase == .ready && pending == nil {
                        Text("Tap the map or search for a place.").font(.subheadline)
                    } else if let route = model.route {
                        ProgressView(value: route.fraction)
                        HStack {
                            Text(route.summary).font(.subheadline.monospacedDigit())
                            Spacer()
                            Button(route.paused ? "Resume" : "Pause") {
                                if route.paused { model.resumeRoute() } else { model.pauseRoute() }
                            }.disabled(model.working)
                        }
                    } else if let pending, !model.working, !expanded {
                        actions(pending)
                    }
                }
            }
            .padding(.horizontal, 16).padding(.top, pending != nil && !expanded ? 22 : 16)
            .padding(.bottom, pending != nil && !expanded ? 4 : 14)
            .onGeometryChange(for: CGFloat.self) { ceil($0.size.height) } action: { value in
                needed = value
                if !expanded && !focused { height = max(68, value) }
            }
            if browsing && !focused && search.query.isEmpty && (library || expanded) && directory == nil && adding == nil {
                libraryContent
            } else if expanded {
                results
            }
            Spacer(minLength: 0)
        }
        .foregroundStyle(.primary)
        .overlay(alignment: .top) {
            Capsule().fill(.secondary.opacity(0.48)).frame(width: 54, height: 5)
                .padding(.top, 5).allowsHitTesting(false)
        }
        .presentationDetents(browsing ? [compact, middle, .large] : [compact, .large], selection: detent)
        .animation(reduced ? nil : .snappy(duration: 0.25), value: height)
    }

    var body: some View {
        content
        .onChange(of: focused) { _, value in if value { expanded = true } }
        .onChange(of: expanded) { _, value in
            guard !value else { return }
            closeSearch()
            // The height can change while the sheet is large, for example by an error text.
            Task { if !expanded { height = max(68, needed) } }
        }
        .onChange(of: browsing) { _, value in if !value { library = false } }
        .onChange(of: dictation.text) { _, text in
            if !text.isEmpty { search.query = text }
        }
        .onChange(of: search.query) { _, query in
            // The person corrects the text: the next word must not replace the correction.
            if dictation.listening, query != dictation.text { dictation.stop() }
            if query != submitted { submitted = nil }
        }
        .onChange(of: search.answered) { _, answered in
            guard answered, let text = submitted, text == search.query else { return }
            submitted = nil
            submit(again: false)
        }
        .onDisappear { dictation.stop() }
        .sheet(isPresented: $accountIsShown) { if let account { AccountView(model: account) } }
        .onChange(of: model.phase, initial: true) { _, phase in
            if case .active = phase {
                if started == nil { started = .now }
                if activePlace == nil, pending == nil { activePlace = selected }
                confirmed = .now
            } else {
                started = nil
                confirmed = nil
                activePlace = nil
                previous = nil
            }
        }
        .onAppear {
            if let query = Demo.searchQuery { expanded = true; search.query = query; focused = true }
        }
        .alert("Name favorite", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Place name", text: $name)
            Button("Save") {
                guard var place = renaming else { return }
                place.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
                place.favorite = true
                save(place)
            }.disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            Button("Cancel", role: .cancel) {}
        }
        .alert("Connection details", isPresented: $details) {
            Button("Copy") { UIPasteboard.general.string = model.detail }
            Button("Done", role: .cancel) {}
        } message: {
            Text(model.detail ?? "")
        }
        .confirmationDialog("Clear recent places and the last search?", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("Clear Recents", role: .destructive) {
                places.clearRecent()
                lastSearch = ""
                closeSearch()
                library = true
            }
        }
    }

    private var closeButton: some View {
        Button {
            if directory != nil { closeSearch() }
            else { selected = nil }
            library = !model.isActive
        } label: {
            Image(systemName: "xmark").font(.system(size: 16, weight: .bold))
                .frame(width: 36, height: 36).background(.secondary.opacity(0.14), in: .circle)
                .frame(width: 44, height: 44).contentShape(.circle)
        }.buttonStyle(.plain).accessibilityLabel(directory == nil ? "Clear selection" : "Close")
    }

    private var prompt: String {
        switch adding {
        case .role(let role): "Add \(role.rawValue)"
        case .favorite: "Add Place"
        case nil: "publik ghost"
        }
    }

    private var searchBox: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").font(.system(size: 17, weight: .medium))
            TextField("Search places", text: $search.query, prompt: Text(prompt).foregroundColor(Color(uiColor: .secondaryLabel)))
                .accessibilityLabel("Search places")
                .focused($focused).autocorrectionDisabled().textInputAutocapitalization(.never)
                .onAppear { if adding != nil { focused = true } }
                .submitLabel(.search).onSubmit { submit() }
            if dictation.listening || search.query.isEmpty {
                Button {
                    if dictation.listening { dictation.stop() }
                    else { focused = true; dictation.start() }
                } label: {
                    Image(systemName: dictation.listening ? "stop.circle.fill" : "mic")
                        .frame(width: 36, height: 44).contentShape(.rect)
                }.accessibilityLabel(dictation.listening ? "Stop dictation" : "Dictate")
            } else {
                Button("Clear search", systemImage: "xmark.circle.fill") { search.query = "" }
                    .labelStyle(.iconOnly).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 12).frame(minHeight: 44)
        .background(.black.opacity(colorScheme == .dark ? 0.19 : 0.065), in: .capsule)
    }

    private var menu: some View {
        Menu {
            if let place = selected {
                placeCommands(place)
                Button("Copy Coordinates", systemImage: "doc.on.doc") { UIPasteboard.general.string = place.coordinates }
            }
        } label: {
            Image(systemName: "ellipsis").font(.headline)
                .frame(width: 36, height: 36).background(.secondary.opacity(0.14), in: .circle)
                .frame(width: 44, height: 44)
        }.accessibilityLabel("More")
    }

    @ViewBuilder private var notices: some View {
        if model.working {
            HStack {
                ProgressView()
                Text(model.planning ? "Finding a route…" : model.phase == .connecting ? "Connecting…" : "Updating…")
            }
        }
        if let message = model.message {
            HStack {
                Text(message).font(.subheadline).fixedSize(horizontal: false, vertical: true)
                if model.detail != nil { Button("Details") { details = true } }
            }
        }
        if model.connectionDropped {
            Button("Pair again", action: pairAgain)
        }
    }

    private var session: some View {
        VStack(spacing: 8) {
            HStack(spacing: 10) {
                Button {
                    withAnimation(reduced ? nil : .snappy) { expanded.toggle() }
                } label: {
                    HStack {
                        Bearing(active: true)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(activePlace?.title ?? (pending == nil ? selected?.title : nil) ?? "Location active").font(.headline).lineLimit(1)
                            HStack(spacing: 6) {
                                Text(model.route == nil ? "Simulating" : model.route?.paused == true ? "Paused" : "Driving")
                                if let started { Text(started, style: .timer).monospacedDigit().fixedSize() }
                            }.font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                    }.contentShape(.rect)
                }.buttonStyle(.plain)
                Button("Stop") { Task { await model.stop() } }
                    .buttonStyle(.bordered).disabled(model.busy)
                if selected != nil && pending == nil && model.route == nil { menu }
                if let account, (!expanded || !canSearch) && pending == nil {
                    AccountButton(model: account) { accountIsShown = true }
                }
            }
            if expanded {
                if let confirmed {
                    LabeledContent("Last location update", value: confirmed.formatted(date: .omitted, time: .standard))
                }
                Button("Return to actual location") { Task { await model.stop() } }.disabled(model.busy)
            }
            if let previous, model.route == nil {
                Button("Undo move to \(activePlace?.title ?? "pin")") { apply(previous, drive: false, undo: true) }
                    .disabled(model.working)
            }
        }.font(.subheadline)
    }

    private func pinTitle(_ place: Place) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(place.title).font(.title2.bold()).lineLimit(2)
            Text(place.secondary).font(.subheadline.monospacedDigit()).foregroundStyle(.secondary).lineLimit(2)
        }.frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 4)
    }

    private func actions(_ place: Place) -> some View {
        let layout = size.isAccessibilitySize ? AnyLayout(VStackLayout()) : AnyLayout(HStackLayout(spacing: 10))
        return layout {
            Button { apply(place, drive: false) } label: {
                Label("Set Location", systemImage: "location.fill")
                    .frame(maxWidth: .infinity, minHeight: 52)
                    .foregroundStyle(.white).background(Color(uiColor: .systemBlue), in: .rect(cornerRadius: 18))
            }.buttonStyle(.plain)
                .accessibilityIdentifier("locationAction")
            Button { apply(place, drive: true) } label: {
                Label("Drive", systemImage: "car.fill")
                    .frame(maxWidth: .infinity, minHeight: 52)
                    .foregroundStyle(Color(uiColor: .systemBlue))
                    .background(Color(uiColor: .systemBlue).opacity(0.14), in: .rect(cornerRadius: 18))
            }.buttonStyle(.plain).disabled(!model.canRoute(to: place.point))
        }.font(.headline).padding(.top, 8)
    }

    private func apply(_ target: Place, drive: Bool, undo: Bool = false) {
        let old = activePlace
        var place = target
        // Undo goes back to the point. Home can have a new address now.
        if undo, let saved = places.items.first(where: { $0.id == target.id }) {
            place = MapScreen.near(saved.point, target.point)
                ? saved : Place(target.point, name: target.name, subtitle: target.subtitle)
        }
        Task { [place] in
            if drive { await model.startRoute(to: place.point) }
            else { await model.setLocation(place.point) }
            guard case .active(let point) = model.phase,
                  drive ? model.route != nil : MapScreen.near(point, place.point) else { return }
            previous = undo || drive ? nil : old
            activePlace = place
            selected = place
            if undo { choose(place) } else { places.save(place) }
        }
    }

    private func placeTitle(_ place: Place) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(place.title).font(.body.weight(.medium)).lineLimit(1)
            Text(place.secondary)
                .font(.subheadline.monospacedDigit()).lineLimit(1).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private var results: some View {
        List {
            if let error = dictation.error, directory == nil, search.query.isEmpty { Text(error).font(.subheadline) }
            if let directory, !focused {
                if directory == .places {
                    ForEach(Place.Role.allCases, id: \.self) { role in
                        if let item = places.favorites.first(where: { $0.role == role }) {
                            rows([item])
                        } else {
                            Button("Add \(role.rawValue)", systemImage: role.symbol) { beginAdding(.role(role)) }
                        }
                    }
                    rows(places.favorites.filter { $0.role == nil })
                    Button("Add Place", systemImage: "plus.circle.fill") { beginAdding(.favorite) }
                } else {
                    rows(places.recent)
                }
            } else if search.query.isEmpty {
                if !lastSearch.isEmpty {
                    Button { search.query = lastSearch; focused = true } label: {
                        Label(lastSearch, systemImage: "magnifyingglass").lineLimit(1)
                    }
                }
                if !places.favorites.isEmpty { Section("Favorites") { rows(places.favorites) } }
                if !places.recent.isEmpty { Section("Recent") { rows(places.recent) } }
            } else if let place = Place.parse(search.query) {
                Button { pick(place) } label: { placeTitle(place) }
            } else {
                let matches = places.named(search.query)
                rows(matches)
                ForEach(search.results, id: \.self) { item in
                    Button { resolve(item) } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(item.title).font(.body.weight(.medium))
                            Text(item.subtitle).font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                }
                if search.query.lowercased().hasPrefix("http") && PlaceSearch.mapsSearch(search.query) == nil {
                    // Since iOS 26, Apple Maps shares short links (maps.apple/p/...) that have no place in them.
                    Text("The app cannot read a place from this link. Type the name of the place, or its coordinates.").foregroundStyle(.secondary)
                } else if search.failed {
                    Text("No result. Check your internet, or try a different name.").foregroundStyle(.secondary)
                } else if search.answered && search.results.isEmpty && matches.isEmpty {
                    Text("No place found. Try a different name, or coordinates.").foregroundStyle(.secondary)
                }
            }
        }
        .listStyle(.plain).scrollContentBackground(.hidden).scrollDismissesKeyboard(.interactively)
        .disabled(!canSearch)
    }

    private var libraryContent: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 30) {
                VStack(alignment: .leading, spacing: 10) {
                    heading("Places") { directory = .places; expanded = true }
                    ScrollView(.horizontal) {
                        HStack(alignment: .top, spacing: 8) {
                            ForEach(Place.Role.allCases, id: \.self) { role in
                                shortcut(role.rawValue, icon: role.symbol, role: role,
                                         item: places.favorites.first { $0.role == role })
                            }
                            ForEach(places.favorites.filter { $0.role == nil }) { item in
                                shortcut(item.title, icon: "star.fill", item: item)
                            }
                            shortcut("Add", icon: "plus")
                        }
                    }.scrollIndicators(.hidden)
                }
                if !places.recent.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        heading("Recents") { directory = .recents; expanded = true }
                        VStack(spacing: 0) {
                            ForEach(places.recent.prefix(5)) { item in
                                if item.id != places.recent.first?.id { Divider().padding(.leading, 60) }
                                placeRow(item).padding(.leading, 14).padding(.trailing, 6)
                            }
                        }.background(Color(uiColor: .tertiarySystemFill), in: .rect(cornerRadius: 22))
                    }
                }
            }.padding(.horizontal, 16).padding(.top, 12).padding(.bottom, 24)
        }
    }

    private func heading(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Text(title).font(.title3.bold())
                Image(systemName: "chevron.right").font(.subheadline.bold()).foregroundStyle(.secondary)
            }
        }.buttonStyle(.plain).padding(.leading, 4)
    }

    private func shortcut(_ title: String, icon: String, role: Place.Role? = nil, item: Place? = nil) -> some View {
        let side: CGFloat = 86
        return Button {
            if let item { pick(item) }
            else { beginAdding(role.map(Addition.role) ?? .favorite) }
        } label: {
            VStack(spacing: 8) {
                Image(systemName: icon).font(.system(size: role == .work ? 38 : role == .home ? 40 : 36, weight: .semibold))
                    .offset(y: role == .home ? -3 : role == .work ? -2 : 0)
                    .foregroundStyle(Color(uiColor: .systemBlue)).frame(width: side, height: side)
                    .background(Color(uiColor: .systemBlue).opacity(0.14), in: .circle)
                VStack(spacing: 0) {
                    Text(title).lineLimit(1)
                    if item == nil && role != nil { Text("Add").foregroundStyle(Color(uiColor: .systemBlue)) }
                }.font(.footnote.weight(.medium))
            }.frame(width: side)
        }.buttonStyle(.plain)
        .accessibilityIdentifier(role?.rawValue ?? item?.id.uuidString ?? "Add Place")
        .contextMenu { if let item { placeCommands(item) } }
    }

    private func beginAdding(_ addition: Addition) {
        // A search from before must not fill the new place.
        request?.cancel()
        submitted = nil
        directory = nil
        adding = addition
        expanded = true
        focused = true
    }

    @ViewBuilder private func placeCommands(_ item: Place) -> some View {
        if let role = item.role {
            Button("Change \(role.rawValue)", systemImage: "pencil") { beginAdding(.role(role)) }
            Button("Remove \(role.rawValue)", systemImage: "trash", role: .destructive) { remove(item) }
        } else {
            Button(item.favorite ? "Remove from Favorites" : "Add to Favorites",
                   systemImage: item.favorite ? "star.slash" : "star") { toggle(item) }
            Button(item.favorite ? "Rename" : "Name Favorite", systemImage: "pencil") { rename(item) }
            if !item.favorite && places.recent.contains(where: { $0.id == item.id }) {
                Button("Remove from Recents", systemImage: "trash", role: .destructive) { remove(item) }
            }
        }
    }

    private func remove(_ item: Place) {
        places.remove(item)
        if selected?.id == item.id { selected = nil; library = !model.isActive }
        if directory == .recents && places.recent.isEmpty { closeSearch(); library = true }
    }

    private func placeRow(_ place: Place) -> some View {
        HStack(spacing: 4) {
            Button { pick(place) } label: {
                HStack(spacing: 12) {
                    Image(systemName: place.role?.symbol ?? (place.favorite ? "star.fill" : "clock.fill"))
                        .font(.system(size: 18, weight: .medium)).foregroundStyle(.white)
                        .frame(width: 34, height: 34)
                        .background(place.favorite ? Color(uiColor: .systemBlue) : Color(uiColor: .systemGray), in: .circle)
                    placeTitle(place)
                    if let origin = model.origin {
                        Text(Measurement(value: RoutePath.distance(origin, place.point), unit: UnitLength.meters),
                             format: .measurement(width: .abbreviated, usage: .road))
                            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                }.frame(minHeight: 68).contentShape(.rect)
            }.buttonStyle(.plain)
            Menu { placeCommands(place) } label: {
                Image(systemName: "ellipsis").font(.body.bold()).foregroundStyle(.secondary)
                    .frame(width: 44, height: 44).contentShape(.rect)
            }.accessibilityLabel("Options for \(place.title)")
        }
    }

    private func rows(_ items: [Place]) -> some View {
        ForEach(items) { place in
            placeRow(place)
            .listRowInsets(.init(top: 0, leading: 20, bottom: 0, trailing: 12))
            .swipeActions(edge: .leading) {
                if place.role == nil {
                    Button(place.favorite ? "Unfavorite" : "Favorite", systemImage: "star") { toggle(place) }.tint(Theme.blue)
                }
            }
            .swipeActions {
                Button("Remove", systemImage: "trash", role: .destructive) { remove(place) }
                if let role = place.role {
                    Button("Change", systemImage: "pencil") { beginAdding(.role(role)) }
                } else {
                    Button("Rename", systemImage: "pencil") { rename(place) }
                }
            }
        }
    }

    private func save(_ place: Place) {
        places.save(place)
        if selected?.id == place.id { selected = place }
        if previous?.id == place.id { previous = place }
        if activePlace?.id == place.id { activePlace = place }
    }

    private func toggle(_ place: Place) {
        var updated = place
        updated.favorite.toggle()
        save(updated)
    }

    private func rename(_ place: Place) { name = place.name; renaming = place }

    /// The Search key opens the place with this name. If there is none, it opens the first row of the list.
    private func submit(again: Bool = true) {
        dictation.stop()
        let text = search.query
        if let place = Place.parse(text) { return pick(place) }
        let name = PlaceSearch.mapsSearch(text) ?? text
        if let place = places.items.first(where: { Places.isName($0.title, name) || Places.isName($0.name, name) }) {
            return pick(place)
        }
        guard search.answered else { submitted = text; return }
        if let result = search.results.first(where: { Places.isName($0.title, name) }) {
            resolve(result)
        } else if let place = places.named(name).first {
            pick(place)
        } else if let result = search.results.first {
            resolve(result)
        } else if search.failed, again {
            submitted = text
            search.retry()
        }
    }

    private func resolve(_ item: MKLocalSearchCompletion) {
        dictation.stop()
        request?.cancel()
        let query = search.query
        request = Task {
            let point = await search.coordinate(of: item)
            guard !Task.isCancelled, search.query == query else { return }
            guard let point else { search.failed = true; return }
            pick(Place(point, name: item.title, subtitle: item.subtitle))
        }
    }

    private func pick(_ place: Place) {
        var place = places.match(place)
        if !search.query.isEmpty { lastSearch = search.query }
        switch adding {
        case .role(let role): place = places.assign(role, to: place)
        case .favorite: place = places.addFavorite(place)
        case nil: places.save(place)
        }
        closeSearch()
        choose(place)
    }

    private func closeSearch() {
        request?.cancel()
        dictation.close()
        submitted = nil
        adding = nil
        directory = nil
        focused = false
        expanded = false
        search.query = ""
    }
}
