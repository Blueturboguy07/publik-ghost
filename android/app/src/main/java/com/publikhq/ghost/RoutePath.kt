package com.publikhq.ghost

import java.io.IOException
import java.net.HttpURLConnection
import java.net.URL
import java.util.Locale
import kotlin.math.asin
import kotlin.math.atan2
import kotlin.math.ceil
import kotlin.math.cos
import kotlin.math.hypot
import kotlin.math.roundToInt
import kotlin.math.sin
import kotlin.math.sqrt
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import org.json.JSONException
import org.json.JSONObject

/**
 * A road path with the distance from its start to each point.
 * The logic is the same as the iPhone app and the Ghost desktop app: the phone moves
 * along the road at 45 mph, and the app sends one location each second.
 */
class RoutePath private constructor(val coordinates: List<Coordinate>, private val cumulative: DoubleArray) {
    val distance: Double get() = cumulative.last()

    /** The point at [meters] from the start. It stays on the path. */
    fun pointAt(meters: Double): Coordinate {
        val target = meters.coerceIn(0.0, distance)
        if (target >= distance) return coordinates.last()
        var low = 1
        var high = cumulative.size - 1
        while (low < high) {
            val middle = (low + high) / 2
            if (cumulative[middle] < target) low = middle + 1 else high = middle
        }
        val a = coordinates[low - 1]
        val b = coordinates[low]
        val length = cumulative[low] - cumulative[low - 1]
        val fraction = if (length > 0) (target - cumulative[low - 1]) / length else 0.0
        // Interpolation on the sphere stays on the segment, also across the date line.
        val angle = distance(a, b) / EARTH_RADIUS
        if (angle < 1e-10) return a
        val x = sin((1 - fraction) * angle) / sin(angle)
        val y = sin(fraction * angle) / sin(angle)
        val aLat = Math.toRadians(a.latitude)
        val aLon = Math.toRadians(a.longitude)
        val bLat = Math.toRadians(b.latitude)
        val bLon = Math.toRadians(b.longitude)
        val vx = x * cos(aLat) * cos(aLon) + y * cos(bLat) * cos(bLon)
        val vy = x * cos(aLat) * sin(aLon) + y * cos(bLat) * sin(bLon)
        val vz = x * sin(aLat) + y * sin(bLat)
        return Coordinate(Math.toDegrees(atan2(vz, hypot(vx, vy))), Math.toDegrees(atan2(vy, vx)))
    }

    override fun equals(other: Any?) = other is RoutePath && other.coordinates == coordinates
    override fun hashCode() = coordinates.hashCode()

    companion object {
        /** 45 mph in meters per second. */
        const val SPEED = 45 * 1609.344 / 3600

        /** The time between two location updates, in seconds. */
        const val INTERVAL = 1.0

        /** A shorter trip is a jump, not a route. */
        const val MINIMUM_DISTANCE = 20.0
        private const val EARTH_RADIUS = 6_371_008.8

        /** Returns null for a path with fewer than two points or less than one meter. */
        fun of(coordinates: List<Coordinate>): RoutePath? {
            if (coordinates.size < 2 || coordinates.any { !it.isValid }) return null
            val cumulative = DoubleArray(coordinates.size)
            for (index in 1 until coordinates.size) {
                cumulative[index] = cumulative[index - 1] + distance(coordinates[index - 1], coordinates[index])
            }
            return if (cumulative.last() >= 1) RoutePath(coordinates, cumulative) else null
        }

        fun distance(a: Coordinate, b: Coordinate): Double {
            val dLat = Math.toRadians(b.latitude - a.latitude)
            val dLon = Math.toRadians(((b.longitude - a.longitude + 540) % 360) - 180)
            val h = sin(dLat / 2) * sin(dLat / 2) +
                cos(Math.toRadians(a.latitude)) * cos(Math.toRadians(b.latitude)) * sin(dLon / 2) * sin(dLon / 2)
            return EARTH_RADIUS * 2 * asin(sqrt(h.coerceIn(0.0, 1.0)))
        }
    }
}

/** A route in progress. */
data class RouteProgress(
    val id: Long,
    val path: RoutePath,
    val traveled: Double = 0.0,
    val paused: Boolean = false,
) {
    val point: Coordinate get() = path.pointAt(traveled)
    val fraction: Double get() = traveled / path.distance
    val remainingSeconds: Double get() = (path.distance - traveled) / RoutePath.SPEED

    /** "1.2 mi · 3 min" */
    val summary: String
        get() {
            val miles = (path.distance - traveled) / 1609.344
            val distance = if (miles < 0.1) "${(miles * 5280).roundToInt()} ft" else String.format(Locale.US, "%.1f mi", miles)
            val seconds = remainingSeconds
            val time = if (seconds < 60) "${ceil(seconds).toInt()} sec" else "${ceil(seconds / 60).toInt()} min"
            return "$distance · $time"
        }
}

/** No road path exists, or the routing service did not answer. [message] is the technical reason. */
class NoRoute(message: String) : Exception(message)

/** Finds the road path between two places. */
fun interface RoutePlanner {
    suspend fun plan(start: Coordinate, end: Coordinate): List<Coordinate>
}

/**
 * Road directions from OSRM, as in the Ghost desktop app (backend/routing.mjs).
 * Android has no built-in directions service. OSRM is free and needs no key.
 */
class OsrmPlanner(private val fetch: (String) -> Pair<Int, String> = ::httpGet) : RoutePlanner {
    override suspend fun plan(start: Coordinate, end: Coordinate): List<Coordinate> = withContext(Dispatchers.IO) {
        // A stop that is not near a road gets "NoSegment". Try a small radius first, so
        // that the route stays on the pin, then a larger one.
        for (radius in RADIUSES) {
            val (status, body) = try {
                fetch(url(start, end, radius))
            } catch (e: IOException) {
                throw NoRoute("Could not reach the routing service: ${e.message}")
            }
            when (val result = parse(status, body)) {
                is Parsed.Path -> return@withContext result.coordinates
                Parsed.NoSegment -> if (radius == RADIUSES.last()) throw NoRoute("One of the places is too far from a road.")
                is Parsed.Failed -> throw NoRoute(result.reason)
            }
        }
        throw NoRoute("No drivable route found.")
    }

    sealed interface Parsed {
        data class Path(val coordinates: List<Coordinate>) : Parsed
        data object NoSegment : Parsed
        data class Failed(val reason: String) : Parsed
    }

    companion object {
        val RADIUSES = listOf(1000, 5000)
        private const val MAX_BODY = 8_000_000

        /** Fixed decimals: OSRM refuses a number such as "5e-7". */
        private fun number(value: Double) = String.format(Locale.US, "%.6f", value).trimEnd('0').trimEnd('.')

        fun url(start: Coordinate, end: Coordinate, radius: Int): String =
            "https://router.project-osrm.org/route/v1/driving/" +
                "${number(start.longitude)},${number(start.latitude)};${number(end.longitude)},${number(end.latitude)}" +
                "?overview=full&geometries=geojson&steps=false&alternatives=false&radiuses=$radius;$radius"

        fun parse(status: Int, body: String): Parsed {
            if (body.length > MAX_BODY) return Parsed.Failed("Route is too large. Choose a shorter path.")
            val json = try {
                JSONObject(body)
            } catch (e: JSONException) {
                null
            }
            val code = json?.optString("code").orEmpty()
            if (status !in 200..299 || code != "Ok") {
                return when (code) {
                    "NoSegment" -> Parsed.NoSegment
                    "NoRoute" -> Parsed.Failed("No drivable route between those places.")
                    else -> Parsed.Failed("Routing service error${if (code.isEmpty()) "" else " ($code)"} (HTTP $status).")
                }
            }
            val geometry = json?.optJSONArray("routes")?.optJSONObject(0)?.optJSONObject("geometry")
            val points = geometry?.optJSONArray("coordinates")
            if (geometry?.optString("type") != "LineString" || points == null || points.length() < 2) {
                return Parsed.Failed("No drivable route found.")
            }
            val coordinates = (0 until points.length()).map { index ->
                val pair = points.optJSONArray(index)
                Coordinate(pair?.optDouble(1) ?: Double.NaN, pair?.optDouble(0) ?: Double.NaN)
            }
            return if (coordinates.all { it.isValid }) Parsed.Path(coordinates) else Parsed.Failed("Invalid route coordinates.")
        }

        private fun httpGet(url: String): Pair<Int, String> {
            val connection = URL(url).openConnection() as HttpURLConnection
            try {
                connection.connectTimeout = 20_000
                connection.readTimeout = 20_000
                connection.setRequestProperty("User-Agent", "publik-ghost-android")
                connection.setRequestProperty("Accept", "application/json")
                val status = connection.responseCode
                val stream = if (status in 200..299) connection.inputStream else connection.errorStream
                return status to (stream?.bufferedReader()?.use { it.readText() } ?: "")
            } finally {
                connection.disconnect()
            }
        }
    }
}
