import MapKit
import Observation

/// Place suggestions for the search field.
@MainActor
@Observable
final class PlaceSearch: NSObject, MKLocalSearchCompleterDelegate {
    var query = "" {
        didSet {
            results = []
            failed = false
            if let name = Self.mapsSearch(query) {
                completer.queryFragment = name
            } else if query.isEmpty || Place.parse(query) != nil || query.lowercased().hasPrefix("http") {
                completer.cancel()
            } else {
                completer.queryFragment = query
            }
        }
    }
    private(set) var results: [MKLocalSearchCompletion] = []
    var failed = false
    @ObservationIgnored private let completer = MKLocalSearchCompleter()

    static func mapsSearch(_ query: String) -> String? {
        guard Place.parse(query) == nil, let url = URLComponents(string: query),
              url.host?.lowercased() == "maps.apple.com" else { return nil }
        let keys = ["address", "daddr", "q", "name"]
        return keys.compactMap { key in
            url.queryItems?.first { $0.name == key }?.value?.replacingOccurrences(of: "+", with: " ")
        }.first
    }

    override init() {
        super.init()
        completer.delegate = self
        completer.resultTypes = [.address, .pointOfInterest]
    }

    func coordinate(of completion: MKLocalSearchCompletion) async -> CLLocationCoordinate2D? {
        let response = try? await MKLocalSearch(request: .init(completion: completion)).start()
        if #available(iOS 26, *) { return response?.mapItems.first?.location.coordinate }
        return response?.mapItems.first?.placemark.coordinate
    }

    nonisolated func completerDidUpdateResults(_ completer: MKLocalSearchCompleter) {
        let found = Array(completer.results.prefix(5))
        Task { @MainActor in
            results = query.isEmpty ? [] : found
        }
    }

    nonisolated func completer(_ completer: MKLocalSearchCompleter, didFailWithError error: Error) {
        Task { @MainActor in failed = true }
    }
}
