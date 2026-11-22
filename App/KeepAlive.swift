import CoreLocation

/// The simulated location stays active only while the app holds its connection.
/// Location updates keep the app running in the background. They also supply
/// the blue dot, which shows the location that the iPhone reports.
@MainActor
final class KeepAlive: NSObject, CLLocationManagerDelegate {
    private let manager = CLLocationManager()

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
        manager.pausesLocationUpdatesAutomatically = false
    }

    /// The last location that the iPhone reported.
    var current: CLLocationCoordinate2D? { manager.location?.coordinate }

    func askPermission() {
        if manager.authorizationStatus == .notDetermined {
            manager.requestWhenInUseAuthorization()
        }
    }

    func start() {
        guard [.authorizedWhenInUse, .authorizedAlways].contains(manager.authorizationStatus) else {
            return
        }
        manager.allowsBackgroundLocationUpdates = true
        manager.startUpdatingLocation()
    }

    func stop() {
        manager.stopUpdatingLocation()
        manager.allowsBackgroundLocationUpdates = false
    }

    nonisolated func locationManager(
        _ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]
    ) {}

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {}
}
