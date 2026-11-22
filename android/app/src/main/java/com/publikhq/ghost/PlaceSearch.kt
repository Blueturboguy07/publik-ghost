package com.publikhq.ghost

import java.net.HttpURLConnection
import java.net.URL
import java.net.URLEncoder
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import org.json.JSONObject

data class Place(val title: String, val subtitle: String, val coordinate: Coordinate)

/** Place suggestions from Photon (photon.komoot.io). It needs no API key. */
object PlaceSearch {
    private const val LIMIT = 5

    /** Results near [near] come first. */
    fun url(query: String, near: Coordinate): String =
        "https://photon.komoot.io/api/?q=${URLEncoder.encode(query, "UTF-8")}&limit=$LIMIT" +
            "&lat=${near.latitude}&lon=${near.longitude}"

    suspend fun search(query: String, near: Coordinate): List<Place> = withContext(Dispatchers.IO) {
        val connection = URL(url(query, near)).openConnection() as HttpURLConnection
        try {
            connection.connectTimeout = 10_000
            connection.readTimeout = 10_000
            connection.setRequestProperty("User-Agent", "publik-ghost-android")
            parse(connection.inputStream.bufferedReader().use { it.readText() })
        } finally {
            connection.disconnect()
        }
    }

    /** Reads a Photon GeoJSON response. */
    fun parse(body: String): List<Place> {
        val features = JSONObject(body).optJSONArray("features") ?: return emptyList()
        return (0 until features.length()).mapNotNull { index ->
            val feature = features.optJSONObject(index) ?: return@mapNotNull null
            val point = feature.optJSONObject("geometry")?.optJSONArray("coordinates") ?: return@mapNotNull null
            val coordinate = Coordinate(point.optDouble(1), point.optDouble(0))
            val properties = feature.optJSONObject("properties") ?: return@mapNotNull null
            fun text(key: String) = properties.optString(key).trim()

            val street = listOf(text("housenumber"), text("street")).filter { it.isNotEmpty() }.joinToString(" ")
            val title = text("name").ifEmpty { street }.ifEmpty { text("city") }
            val subtitle = listOf(street, text("city"), text("state"), text("country"))
                .filter { it.isNotEmpty() && it != title }
                .distinct()
                .joinToString(", ")
            if (title.isEmpty() || !coordinate.isValid) null else Place(title, subtitle, coordinate)
        }.take(LIMIT)
    }
}
