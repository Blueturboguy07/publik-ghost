import MapKit
import SwiftUI

struct Place: Identifiable, Codable, Equatable {
    enum Role: String, Codable, CaseIterable {
        case home = "Home", work = "Work"
        var symbol: String { self == .home ? "house.fill" : "briefcase.fill" }
    }
    var id = UUID()
    var name: String
    var subtitle: String
    var favorite = false
    var role: Role?
    var title: String { role?.rawValue ?? name }
    var secondary: String {
        if role != nil, name != "Dropped pin", name != title { return name }
        return subtitle.isEmpty ? coordinates : subtitle
    }
    let latitude: Double
    let longitude: Double
    var point: CLLocationCoordinate2D { .init(latitude: latitude, longitude: longitude) }
    var coordinates: String { String(format: "%.5f, %.5f", latitude, longitude) }

    init(_ point: CLLocationCoordinate2D, name: String = "Dropped pin", subtitle: String = "") {
        latitude = point.latitude
        longitude = point.longitude
        self.name = name
        self.subtitle = subtitle
    }

    static func parse(_ text: String) -> Place? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var raw = trimmed
        var title = "Dropped pin"
        if let url = URLComponents(string: trimmed), url.host?.lowercased() == "maps.apple.com" {
            let fields = url.queryItems ?? []
            func field(_ key: String) -> String? { fields.first { $0.name == key }?.value }
            guard let value = field("coordinate") ?? field("ll") ?? field("daddr") ?? field("q") else { return nil }
            raw = value
            title = [field("name"), field("q"), field("address")].compactMap { $0 }
                .first { !$0.isEmpty && numbers($0) == nil }?.replacingOccurrences(of: "+", with: " ") ?? title
        }
        guard let (lat, lon) = numbers(raw), abs(lat) <= 90, abs(lon) <= 180 else { return nil }
        return Place(.init(latitude: lat, longitude: lon), name: title)
    }

    /// "41.88, -87.62", "41.88 -87.62" and "41.88° N, 87.62° W". "50 N 100 W" is an address in Utah.
    private static func numbers(_ text: String) -> (Double, Double)? {
        let form = #/\s*([+-]?\d+(?:\.\d+)?)\s*(°?)\s*([NnSs]?)(\s*[,;]\s*|\s+)([+-]?\d+(?:\.\d+)?)\s*°?\s*([EeWw]?)\s*/#
        guard let match = text.wholeMatch(of: form)?.output, let lat = Double(match.1), let lon = Double(match.5) else { return nil }
        let hasMark = match.4.contains { ",;".contains($0) } || !match.2.isEmpty
        guard hasMark || (match.1.contains(".") && match.5.contains(".")) else { return nil }
        // Some texts have the minus sign and the letter: "41.88° N, -87.62° W".
        return (match.3.lowercased() == "s" ? -abs(lat) : lat, match.6.lowercased() == "w" ? -abs(lon) : lon)
    }
}

@MainActor @Observable
final class Places {
    private let defaults: UserDefaults
    private(set) var items: [Place]
    var favorites: [Place] { items.filter(\.favorite) }
    var recent: [Place] { items.filter { !$0.favorite } }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        items = (try? JSONDecoder().decode([Place].self, from: defaults.data(forKey: "places") ?? Data())) ?? []
    }

    func match(_ place: Place) -> Place {
        if let exact = items.first(where: { $0.id == place.id }) { return exact }
        if place.role != nil || place.favorite { return place }
        return items.first { RoutePath.distance($0.point, place.point) < 2 } ?? place
    }

    @discardableResult
    func assign(_ role: Place.Role, to source: Place) -> Place {
        var assigned = source
        let old = items.first { $0.role == role }
        if source.role != nil || source.favorite {
            assigned.id = old?.id ?? UUID()
        } else {
            items.removeAll { $0.id == source.id }
            assigned.id = old?.id ?? source.id
        }
        assigned.role = role
        assigned.favorite = true
        save(assigned)
        return assigned
    }

    /// A new favorite. The same place is a favorite one time only, but it can also be Home or Work.
    @discardableResult
    func addFavorite(_ source: Place) -> Place {
        if let saved = favorites.first(where: { $0.role == nil && RoutePath.distance($0.point, source.point) < 2 }) { return saved }
        var place = source
        if place.role != nil { place.id = UUID(); place.role = nil }
        place.favorite = true
        save(place)
        return place
    }

    /// "Madrid" is the name of "Madrid" and "Madrid, Spain", not of "Madrid Tile Inc".
    static func isName(_ name: String, _ text: String) -> Bool {
        func plain(_ value: String) -> String {
            value.trimmingCharacters(in: .whitespacesAndNewlines)
                .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        }
        let name = plain(name), text = plain(text)
        return !text.isEmpty && (name == text || name.hasPrefix(text + ","))
    }

    /// The saved places that have the text in their name.
    func named(_ text: String) -> [Place] {
        items.filter { $0.title.localizedCaseInsensitiveContains(text) || $0.name.localizedCaseInsensitiveContains(text) }
    }

    func save(_ place: Place) {
        let existing = match(place)
        items.removeAll { $0.id == existing.id || $0.id == place.id }
        items.insert(existing.id == place.id ? place : existing, at: 0)
        if recent.count > 20, let last = items.lastIndex(where: { !$0.favorite }) { items.remove(at: last) }
        persist()
    }

    func remove(_ place: Place) {
        items.removeAll { $0.id == place.id }
        persist()
    }

    func clearRecent() {
        items.removeAll { !$0.favorite }
        persist()
    }

    private func persist() {
        defaults.set(try? JSONEncoder().encode(favorites), forKey: "places")
    }
}
