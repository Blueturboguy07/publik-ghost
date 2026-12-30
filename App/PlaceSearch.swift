import MapKit
import Observation

/// Place suggestions for the search field.
@MainActor
@Observable
final class PlaceSearch: NSObject, MKLocalSearchCompleterDelegate {
    var query = "" {
        didSet {
            guard query != oldValue else { return }
            failed = false
            answered = false
            let isText = Place.parse(query) == nil && !query.lowercased().hasPrefix("http")
            let fragment = Self.mapsSearch(query) ?? (isText ? query : "")
            if fragment.isEmpty { results = [] }
            // An empty text, not cancel(): after a cancel, the same text gives no answer a second time.
            completer.queryFragment = fragment
        }
    }
    private(set) var results: [MKLocalSearchCompletion] = []
    /// The results belong to the text in the field. Until then, the results of the text before stay on the screen.
    private(set) var answered = false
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

    /// The person taps Search again after an error, for example with no internet.
    func retry() {
        failed = false
        answered = false
        let fragment = completer.queryFragment
        completer.queryFragment = ""
        completer.queryFragment = fragment
    }

    func coordinate(of completion: MKLocalSearchCompletion) async -> CLLocationCoordinate2D? {
        let response = try? await MKLocalSearch(request: .init(completion: completion)).start()
        if #available(iOS 26, *) { return response?.mapItems.first?.location.coordinate }
        return response?.mapItems.first?.placemark.coordinate
    }

    nonisolated func completerDidUpdateResults(_ completer: MKLocalSearchCompleter) {
        let found = Array(completer.results.prefix(5))
        let fragment = completer.queryFragment
        Task { @MainActor in
            guard fragment == self.completer.queryFragment else { return }
            results = fragment.isEmpty ? [] : found
            answered = true
        }
    }

    nonisolated func completer(_ completer: MKLocalSearchCompleter, didFailWithError error: Error) {
        let fragment = completer.queryFragment
        Task { @MainActor in
            // An empty text gives an error too.
            guard !fragment.isEmpty, fragment == self.completer.queryFragment else { return }
            results = []
            answered = true
            failed = true
        }
    }
}
