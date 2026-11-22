import CoreLocation
import MapKit

/// A road path with the distance from its start to each point.
/// The logic is the same as the Ghost desktop app: the phone moves along the
/// road at 45 mph, and the app sends one location each second.
struct RoutePath: Equatable {
    /// 45 mph in metres per second.
    static let speed = 45 * 1609.344 / 3600
    /// The time between two location updates, in seconds.
    static let interval = 1.0
    /// A shorter trip is a jump, not a route.
    static let minimumDistance = 20.0
    private static let earthRadius = 6_371_008.8

    let coordinates: [CLLocationCoordinate2D]
    private let cumulative: [Double]

    var distance: Double { cumulative[cumulative.count - 1] }

    /// Returns nil for a path with fewer than two points or less than one metre.
    init?(_ coordinates: [CLLocationCoordinate2D]) {
        guard coordinates.count >= 2, coordinates.allSatisfy(CLLocationCoordinate2DIsValid) else {
            return nil
        }
        var cumulative = [0.0]
        for index in 1..<coordinates.count {
            cumulative.append(
                cumulative[index - 1] + Self.distance(coordinates[index - 1], coordinates[index]))
        }
        guard cumulative[cumulative.count - 1] >= 1 else { return nil }
        self.coordinates = coordinates
        self.cumulative = cumulative
    }

    static func distance(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Double {
        let dLat = radians(b.latitude - a.latitude)
        let dLon = radians((b.longitude - a.longitude + 540).truncatingRemainder(dividingBy: 360) - 180)
        let h =
            sin(dLat / 2) * sin(dLat / 2)
            + cos(radians(a.latitude)) * cos(radians(b.latitude)) * sin(dLon / 2) * sin(dLon / 2)
        return earthRadius * 2 * asin(sqrt(min(1, max(0, h))))
    }

    /// The point at `metres` from the start. It stays on the path.
    func point(at metres: Double) -> CLLocationCoordinate2D {
        let target = min(distance, max(0, metres))
        if target >= distance { return coordinates[coordinates.count - 1] }
        var low = 1
        var high = cumulative.count - 1
        while low < high {
            let middle = (low + high) / 2
            if cumulative[middle] < target { low = middle + 1 } else { high = middle }
        }
        let a = coordinates[low - 1]
        let b = coordinates[low]
        let length = cumulative[low] - cumulative[low - 1]
        let fraction = length > 0 ? (target - cumulative[low - 1]) / length : 0
        // Interpolation on the sphere stays on the segment, also across the date line.
        let angle = Self.distance(a, b) / Self.earthRadius
        guard angle >= 1e-10 else { return a }
        let x = sin((1 - fraction) * angle) / sin(angle)
        let y = sin(fraction * angle) / sin(angle)
        let aLat = Self.radians(a.latitude)
        let aLon = Self.radians(a.longitude)
        let bLat = Self.radians(b.latitude)
        let bLon = Self.radians(b.longitude)
        let vx = x * cos(aLat) * cos(aLon) + y * cos(bLat) * cos(bLon)
        let vy = x * cos(aLat) * sin(aLon) + y * cos(bLat) * sin(bLon)
        let vz = x * sin(aLat) + y * sin(bLat)
        return CLLocationCoordinate2D(
            latitude: atan2(vz, hypot(vx, vy)) * 180 / .pi, longitude: atan2(vy, vx) * 180 / .pi)
    }

    private static func radians(_ degrees: Double) -> Double { degrees * .pi / 180 }
}

/// A route in progress.
struct RouteProgress: Equatable {
    let id = UUID()
    let path: RoutePath
    var traveled = 0.0
    var paused = false

    var point: CLLocationCoordinate2D { path.point(at: traveled) }
    var fraction: Double { traveled / path.distance }
    var remainingSeconds: Double { (path.distance - traveled) / RoutePath.speed }

    /// "1.2 mi · 3 min"
    var summary: String {
        let miles = (path.distance - traveled) / 1609.344
        let distance = miles < 0.1 ? "\(Int((miles * 5280).rounded())) ft" : String(format: "%.1f mi", miles)
        let seconds = remainingSeconds
        let time = seconds < 60 ? "\(Int(seconds.rounded(.up))) sec" : "\(Int((seconds / 60).rounded(.up))) min"
        return "\(distance) · \(time)"
    }
}

/// Finds the road path between two places.
protocol RoutePlanner: Sendable {
    func plan(from start: CLLocationCoordinate2D, to end: CLLocationCoordinate2D) async throws
        -> [CLLocationCoordinate2D]
}

struct NoRoute: Error {}

/// Road directions from Apple Maps. The desktop app uses OSRM; the path logic is the same.
struct AppleRoutePlanner: RoutePlanner {
    func plan(from start: CLLocationCoordinate2D, to end: CLLocationCoordinate2D) async throws
        -> [CLLocationCoordinate2D]
    {
        let request = MKDirections.Request()
        request.source = MKMapItem(placemark: MKPlacemark(coordinate: start))
        request.destination = MKMapItem(placemark: MKPlacemark(coordinate: end))
        request.transportType = .automobile
        let response = try await MKDirections(request: request).calculate()
        guard let line = response.routes.first?.polyline, line.pointCount >= 2 else { throw NoRoute() }
        var points = [CLLocationCoordinate2D](
            repeating: kCLLocationCoordinate2DInvalid, count: line.pointCount)
        line.getCoordinates(&points, range: NSRange(location: 0, length: line.pointCount))
        return points
    }
}
