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
            title = field("name") ?? "Dropped pin"
        }
        let parts = raw.components(separatedBy: ",")
        guard parts.count == 2,
              let lat = Double(parts[0].trimmingCharacters(in: .whitespaces)),
              let lon = Double(parts[1].trimmingCharacters(in: .whitespaces)),
              lat.isFinite, lon.isFinite, abs(lat) <= 90, abs(lon) <= 180 else { return nil }
        return Place(.init(latitude: lat, longitude: lon), name: title)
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
