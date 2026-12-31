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
        for text in ["41.88 -87.62", "41.88;-87.62", "41.88° N, 87.62° W", "41.88°N 87.62°W", "41.88° N, -87.62° W", "41.88 N 87.62 W", " 41.88 , -87.62 "] {
            XCTAssertEqual(Place.parse(text)?.point, chicago, text)
        }
        for text in ["33.87° S, 151.21° E", "-33.87° S, 151.21° E", "-33.87, 151.21"] {
            let sydney = try XCTUnwrap(Place.parse(text), text)
            XCTAssertEqual(sydney.point, .init(latitude: -33.87, longitude: 151.21), text)
        }
        // Addresses, and the short link of Apple Maps, have no coordinates.
        for text in ["12 34", "50 N 100 W", "75 S 100 E", "41 88th Ave", "10 Downing St", "1, 2, 3", "https://maps.apple/p/abc", "41.88"] { XCTAssertNil(Place.parse(text), text) }
        XCTAssertEqual(Place.parse("https://maps.apple.com/?address=201%20E%20Randolph&ll=41.88,-87.62&q=Millennium%20Park")?.name, "Millennium Park")
        XCTAssertEqual(Place.parse("https://maps.apple.com/place?coordinate=41.88,-87.62&name=Millennium+Park")?.name, "Millennium Park")
        XCTAssertEqual(Place.parse("https://maps.apple.com/?q=41.88,-87.62")?.name, "Dropped pin")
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

    func testTheSearchKeyKnowsAnExactName() {
        for name in ["Madrid", "madrid", "Madrid, Spain"] { XCTAssertTrue(Places.isName(name, "Madrid "), name) }
        for name in ["Madrid Tile Inc", "New Madrid", "Mad"] { XCTAssertFalse(Places.isName(name, "Madrid"), name) }
        XCTAssertFalse(Places.isName("Madrid", " "))
        XCTAssertTrue(Places.isName("Zürich, Switzerland", "zurich"))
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

    func testAFavoriteIsThereOneTime() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let places = Places(defaults: defaults)
        let home = places.assign(.home, to: Place(chicago, name: "Address"))
        let star = places.addFavorite(home)
        XCTAssertNotEqual(star.id, home.id)
        places.save(home)
        XCTAssertEqual(places.addFavorite(home), star)
        XCTAssertEqual(places.favorites.count, 2)
        XCTAssertEqual(places.named("home"), [home])
        XCTAssertEqual(places.named("addr").count, 2)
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
