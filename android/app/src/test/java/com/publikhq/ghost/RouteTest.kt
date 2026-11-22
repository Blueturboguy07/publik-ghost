package com.publikhq.ghost

import java.io.IOException
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class RoutePathTest {
    private val a = Coordinate(41.0, -87.0)
    private val b = Coordinate(41.0, -86.99)
    private val c = Coordinate(41.01, -86.99)

    @Test
    fun speedIs45MilesPerHourWithOneUpdateEachSecond() {
        assertEquals(20.1168, RoutePath.SPEED, 0.0001)
        assertEquals(1.0, RoutePath.INTERVAL, 0.0)
    }

    @Test
    fun measuresThePathAndFindsPointsOnIt() {
        val path = RoutePath.of(listOf(a, b, c))!!
        val first = RoutePath.distance(a, b)
        val second = RoutePath.distance(b, c)
        assertEquals(839.2, first, 1.0)
        assertEquals(1111.9, second, 1.0)
        assertEquals(first + second, path.distance, 0.001)
        assertEquals(a, path.pointAt(-5.0))
        assertEquals(c, path.pointAt(path.distance + 5))
        // Half of the first segment: same latitude, half of the longitude.
        val half = path.pointAt(first / 2)
        assertEquals(41.0, half.latitude, 0.0001)
        assertEquals(-86.995, half.longitude, 0.0001)
        // After the corner the point is on the second segment.
        val later = path.pointAt(first + second / 4)
        assertEquals(-86.99, later.longitude, 0.0001)
        assertEquals(41.0025, later.latitude, 0.0001)
    }

    @Test
    fun refusesAPathThatIsTooShort() {
        assertNull(RoutePath.of(listOf(a)))
        assertNull(RoutePath.of(listOf(a, a)))
        assertNull(RoutePath.of(listOf(a, Coordinate(Double.NaN, 0.0))))
    }

    @Test
    fun summaryShowsDistanceAndTimeLeft() {
        val path = RoutePath.of(listOf(a, b, c))!!
        assertEquals("1.2 mi · 2 min", RouteProgress(1, path).summary)
        assertEquals("368 ft · 6 sec", RouteProgress(1, path, traveled = path.distance - 112.2).summary)
    }
}

class RouteModelTest {
    private val start = Coordinate(41.0, -87.0)
    private val end = Coordinate(41.0, -86.999)

    @Test
    fun routeStartsAtTheRealLocationAndMoves20MetersEachSecond() = runBlocking {
        val engine = FakeEngine(real = start)
        val model = connected(engine)
        assertTrue(model.canRoute(end))
        assertFalse(model.canRoute(start))
        model.startRoute(end)
        assertEquals(Phase.Active(start), model.state.value.phase)
        assertEquals(RoutePath.distance(start, end), model.state.value.route!!.path.distance, 0.001)

        model.advanceRoute(1.0)
        assertEquals(RoutePath.SPEED, model.state.value.route!!.traveled, 0.001)
        val point = (model.state.value.phase as Phase.Active).target
        assertEquals(RoutePath.SPEED, RoutePath.distance(start, point), 0.01)

        // Pause holds the place.
        model.pauseRoute()
        model.advanceRoute(1.0)
        assertEquals(RoutePath.SPEED, model.state.value.route!!.traveled, 0.001)
        assertTrue(model.state.value.route!!.paused)

        // Arrival: the route ends, and the phone holds the exact destination.
        model.resumeRoute()
        model.advanceRoute(600.0)
        assertNull(model.state.value.route)
        assertEquals(Phase.Active(end), model.state.value.phase)
        assertEquals(start, engine.sets.first())
        assertEquals(end, engine.sets.last())
    }

    @Test
    fun nextRouteStartsAtTheSimulatedLocation() = runBlocking {
        val engine = FakeEngine(real = null)
        val model = connected(engine)
        assertFalse(model.canRoute(end))
        model.setLocation(start)
        assertTrue(model.canRoute(end))
        model.startRoute(end)
        assertEquals(start, model.state.value.route!!.path.coordinates.first())
        // Skip the route: a jump ends it.
        model.setLocation(end)
        assertNull(model.state.value.route)
        assertEquals(Phase.Active(end), model.state.value.phase)
    }

    @Test
    fun aPlaceNearerThan20MetersIsAJump() {
        val model = connected(FakeEngine(real = start))
        assertFalse(model.canRoute(start.copy(latitude = start.latitude + 0.00017))) // 19 m
        assertTrue(model.canRoute(start.copy(latitude = start.latitude + 0.00019))) // 21 m
    }

    @Test
    fun noRoadRouteKeepsTheConnectionAndShowsTheReason() = runBlocking {
        val engine = FakeEngine(real = start)
        val model = connected(engine) { _, _ -> throw NoRoute("No drivable route between those places.") }
        model.startRoute(end)
        val state = model.state.value
        assertNull(state.route)
        assertEquals(Phase.Ready, state.phase)
        assertEquals("No road route there.", state.message)
        assertEquals("No drivable route between those places.", state.detail)
        assertFalse(state.busy || state.planning)
    }

    @Test
    fun stopEndsTheRouteAndALostEngineEndsIt() = runBlocking {
        val engine = FakeEngine(real = start)
        val model = connected(engine)
        model.startRoute(end)
        model.stop()
        assertNull(model.state.value.route)
        assertEquals(Phase.Ready, model.state.value.phase)

        model.startRoute(end)
        assertNotNull(model.state.value.route)
        engine.failStart = true
        model.advanceRoute(1.0)
        assertNull(model.state.value.route)
        assertEquals(Phase.Idle, model.state.value.phase)
        assertEquals("lost: refused", model.state.value.detail)
    }

    @Test
    fun routeDoesNotStartBeforeConnect() = runBlocking {
        val engine = FakeEngine(real = start)
        val model = GhostModel(engine)
        model.startRoute(end)
        assertNull(model.state.value.route)
        assertTrue(engine.sets.isEmpty())
    }
}

class OsrmPlannerTest {
    private val start = Coordinate(41.8786, -87.629)
    private val end = Coordinate(0.0000005, -87.6233)
    private val ok = """{"code":"Ok","routes":[{"geometry":{"type":"LineString","coordinates":[[-87.629,41.8786],[-87.6233,41.8826]]}}]}"""

    @Test
    fun urlUsesFixedDecimalsAndTheRadius() {
        assertEquals(
            "https://router.project-osrm.org/route/v1/driving/-87.629,41.8786;-87.6233,0.000001" +
                "?overview=full&geometries=geojson&steps=false&alternatives=false&radiuses=1000;1000",
            OsrmPlanner.url(start, end, 1000),
        )
    }

    @Test
    fun readsThePath() = runBlocking {
        val planner = OsrmPlanner { 200 to ok }
        assertEquals(listOf(Coordinate(41.8786, -87.629), Coordinate(41.8826, -87.6233)), planner.plan(start, end))
    }

    @Test
    fun triesTheLargerRadiusAfterNoSegment() = runBlocking {
        val urls = mutableListOf<String>()
        val planner = OsrmPlanner { url ->
            urls += url
            if (url.endsWith("radiuses=1000;1000")) 400 to """{"code":"NoSegment"}""" else 200 to ok
        }
        assertEquals(2, planner.plan(start, end).size)
        assertEquals(2, urls.size)
        assertTrue(urls[1].endsWith("radiuses=5000;5000"))
    }

    private fun failure(fetch: (String) -> Pair<Int, String>): String = runBlocking {
        try {
            OsrmPlanner(fetch).plan(start, end)
            "no failure"
        } catch (e: NoRoute) {
            e.message.orEmpty()
        }
    }

    @Test
    fun reportsEachErrorCase() {
        assertEquals("One of the places is too far from a road.", failure { 400 to """{"code":"NoSegment"}""" })
        assertEquals("No drivable route between those places.", failure { 400 to """{"code":"NoRoute"}""" })
        assertEquals("Routing service error (InvalidQuery) (HTTP 400).", failure { 400 to """{"code":"InvalidQuery"}""" })
        assertEquals("Routing service error (HTTP 502).", failure { 502 to "Bad Gateway" })
        assertEquals("No drivable route found.", failure { 200 to """{"code":"Ok","routes":[]}""" })
        assertEquals("Could not reach the routing service: offline", failure { throw IOException("offline") })
        assertEquals("Route is too large. Choose a shorter path.", failure { 200 to "x".repeat(8_000_001) })
    }
}
