package com.publikhq.ghost

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class PlaceSearchTest {
    @Test
    fun readsTitleSubtitleAndCoordinate() {
        val body = """
            {"type":"FeatureCollection","features":[
              {"geometry":{"type":"Point","coordinates":[-87.6237,41.8789]},
               "properties":{"name":"Willis Tower","housenumber":"233","street":"South Wacker Drive",
                             "city":"Chicago","state":"Illinois","country":"United States"}},
              {"geometry":{"type":"Point","coordinates":[-87.62,41.88]},
               "properties":{"housenumber":"1","street":"Main Street","city":"Chicago"}},
              {"geometry":{"type":"Point","coordinates":[2.35,48.85]},
               "properties":{"name":"Paris","city":"Paris","country":"France"}},
              {"geometry":{"type":"Point","coordinates":[999,0]},"properties":{"name":"Broken"}},
              {"geometry":{"type":"Point","coordinates":[0,0]},"properties":{}}
            ]}
        """.trimIndent()

        val places = PlaceSearch.parse(body)

        assertEquals(
            listOf(
                Place(
                    "Willis Tower",
                    "233 South Wacker Drive, Chicago, Illinois, United States",
                    Coordinate(41.8789, -87.6237),
                ),
                Place("1 Main Street", "Chicago", Coordinate(41.88, -87.62)),
                Place("Paris", "France", Coordinate(48.85, 2.35)),
            ),
            places,
        )
    }

    @Test
    fun emptyResponseHasNoPlaces() {
        assertEquals(emptyList<Place>(), PlaceSearch.parse("""{"features":[]}"""))
        assertEquals(emptyList<Place>(), PlaceSearch.parse("{}"))
    }

    @Test
    fun urlEncodesTheQueryAndAsksForFive() {
        val url = PlaceSearch.url("Willis Tower & co", Coordinate(41.8826, -87.6233))
        assertTrue(url, url.startsWith("https://photon.komoot.io/api/?q=Willis+Tower+%26+co&limit=5"))
        assertTrue(url, url.endsWith("&lat=41.8826&lon=-87.6233"))
    }
}
