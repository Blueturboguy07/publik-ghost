import MapKit
import XCTest
@testable import publik_ghost

@MainActor
final class PlacesTests: XCTestCase {
    private let chicago = CLLocationCoordinate2D(latitude: 41.88, longitude: -87.62)

    func testPlaceParsingAndPersistence() throws {
        let place = try XCTUnwrap(Place.parse("https://maps.apple.com/?ll=41.88%2C-87.62"))
        XCTAssertEqual(place.point, chicago)
        XCTAssertEqual(Place.parse("41.88, -87.62")?.point, chicago)
        XCTAssertNil(Place.parse("91, -87"))
        XCTAssertNil(Place.parse("nan, -87"))
        XCTAssertNil(Place.parse("https://example.org/?ll=1,2"))
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let places = Places(defaults: defaults)
        var saved = place
        saved.favorite = true
        saved.name = "Downtown"
        places.save(saved)
        places.save(Place(chicago))
        XCTAssertEqual(Places(defaults: defaults).favorites, [saved])
        places.remove(saved)
        XCTAssertTrue(Places(defaults: defaults).items.isEmpty)
    }

    func testHomeWorkAndCustomNamesPersistIndependently() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let places = Places(defaults: defaults)
        var favorite = Place(chicago, name: "Studio")
        favorite.favorite = true
        places.save(favorite)
        let home = places.assign(.home, to: favorite)
        let work = places.assign(.work, to: home)
        XCTAssertNotEqual(work.id, home.id)
        XCTAssertEqual(places.favorites.count, 3)
        let other = Place(Demo.routeStart, name: "New address")
        places.save(other)
        let newHome = places.assign(.home, to: other)
        XCTAssertEqual(newHome.id, home.id)
        XCTAssertEqual(newHome.secondary, "New address")
        places.clearRecent()
        let restored = Places(defaults: defaults)
        XCTAssertEqual(restored.favorites, [newHome, work, favorite])
        restored.remove(work)
        XCTAssertEqual(restored.favorites, [newHome, favorite])
    }

    func testRecentsStayInMemory() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let places = Places(defaults: defaults)
        places.save(Place(chicago))
        XCTAssertEqual(places.recent.count, 1)
        XCTAssertTrue(Places(defaults: defaults).items.isEmpty)
        places.clearRecent()
        XCTAssertTrue(places.items.isEmpty)
    }
}
