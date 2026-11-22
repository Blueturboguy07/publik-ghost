package com.publikhq.ghost

import android.annotation.SuppressLint
import android.content.Context
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner
import org.maplibre.android.camera.CameraPosition
import org.maplibre.android.geometry.LatLng
import org.maplibre.android.location.LocationComponentActivationOptions
import org.maplibre.android.location.modes.CameraMode
import org.maplibre.android.location.modes.RenderMode
import org.maplibre.android.maps.MapLibreMap
import org.maplibre.android.maps.MapLibreMapOptions
import org.maplibre.android.maps.MapView
import org.maplibre.android.maps.Style
import org.maplibre.android.style.layers.CircleLayer
import org.maplibre.android.style.layers.FillExtrusionLayer
import org.maplibre.android.style.layers.LineLayer
import org.maplibre.android.style.layers.Property
import org.maplibre.android.style.layers.PropertyFactory
import org.maplibre.android.style.sources.GeoJsonSource
import org.maplibre.geojson.Feature
import org.maplibre.geojson.FeatureCollection
import org.maplibre.geojson.LineString
import org.maplibre.geojson.Point

/**
 * Free OpenStreetMap tiles from OpenFreeMap. No API key.
 * The two styles have the colors of the iPhone map. tools/make_map_style.py makes them.
 */
private const val LIGHT_STYLE = "asset://map-light.json"
private const val DARK_STYLE = "asset://map-dark.json"
private const val ROUTE = "ghost-route"
private const val DOT = "ghost-route-dot"
private const val BLUE = 0xFF087BFF.toInt()

/**
 * MapLibre map that reports the coordinate at its center.
 * [attributionBottom] keeps the attribution button above the bottom card (pixels).
 */
@Composable
fun GhostMap(
    start: Coordinate,
    zoom: Double,
    dark: Boolean,
    showUser: Boolean,
    route: List<Coordinate>?,
    routePoint: Coordinate?,
    attributionBottom: Int,
    onReady: (MapLibreMap) -> Unit,
    onCenter: (Coordinate) -> Unit,
    onTap: () -> Unit,
) {
    val context = LocalContext.current
    val mapView = remember {
        val camera = CameraPosition.Builder().target(LatLng(start.latitude, start.longitude)).zoom(zoom).build()
        val options = MapLibreMapOptions.createFromAttributes(context)
            .camera(camera)
            .compassEnabled(false)
            .logoEnabled(false)
            .attributionEnabled(true)
            .textureMode(true) // A texture view: the glass panels can blur the map behind them.
        MapView(context, options).apply { onCreate(null) }
    }
    var map by remember { mutableStateOf<MapLibreMap?>(null) }
    var style by remember { mutableStateOf<Style?>(null) }
    val ready by rememberUpdatedState(onReady)
    val center by rememberUpdatedState(onCenter)
    val tap by rememberUpdatedState(onTap)

    MapLifecycle(mapView)

    LaunchedEffect(mapView) {
        mapView.getMapAsync { loaded ->
            fun report() {
                val target = loaded.cameraPosition.target?.wrap() ?: return
                center(Coordinate(target.latitude, target.longitude))
            }
            loaded.addOnCameraMoveListener { report() }
            loaded.addOnCameraIdleListener { report() }
            loaded.addOnMapClickListener { tap(); false }
            map = loaded
            ready(loaded)
        }
    }

    // The map is dark when the phone is dark, like Apple Maps.
    LaunchedEffect(map, dark) {
        style = null
        map?.setStyle(Style.Builder().fromUri(if (dark) DARK_STYLE else LIGHT_STYLE)) { loaded ->
            // A flat map, like the iPhone app: no 3D buildings.
            loaded.layers.filter { it is FillExtrusionLayer }.forEach { loaded.removeLayer(it) }
            style = loaded
        }
    }

    // The road path of the route, and the simulated location on it.
    LaunchedEffect(style, route) {
        style?.let { drawRoute(it, route) }
    }
    LaunchedEffect(style, routePoint) {
        style?.let { drawDot(it, routePoint) }
    }

    val margin = with(LocalDensity.current) { 16.dp.roundToPx() }
    LaunchedEffect(map, attributionBottom) {
        map?.uiSettings?.setAttributionMargins(margin, 0, 0, attributionBottom + margin / 2)
    }

    // The blue dot shows the location that the phone reports, so the user can check the result.
    LaunchedEffect(style, showUser) {
        val loadedMap = map
        val loadedStyle = style
        if (showUser && loadedMap != null && loadedStyle != null) showUserDot(context, loadedMap, loadedStyle)
    }

    AndroidView(factory = { mapView }, modifier = Modifier.fillMaxSize())
}

private fun drawRoute(style: Style, route: List<Coordinate>?) {
    val line = route?.let { path -> LineString.fromLngLats(path.map { Point.fromLngLat(it.longitude, it.latitude) }) }
    val data = FeatureCollection.fromFeatures(listOfNotNull(line?.let { Feature.fromGeometry(it) }))
    val source = style.getSourceAs<GeoJsonSource>(ROUTE)
    if (source != null) {
        source.setGeoJson(data)
        return
    }
    style.addSource(GeoJsonSource(ROUTE, data))
    style.addLayer(
        LineLayer(ROUTE, ROUTE).withProperties(
            PropertyFactory.lineColor(BLUE),
            PropertyFactory.lineWidth(5f),
            PropertyFactory.lineCap(Property.LINE_CAP_ROUND),
            PropertyFactory.lineJoin(Property.LINE_JOIN_ROUND),
        ),
    )
}

private fun drawDot(style: Style, point: Coordinate?) {
    val data = FeatureCollection.fromFeatures(
        listOfNotNull(point?.let { Feature.fromGeometry(Point.fromLngLat(it.longitude, it.latitude)) }),
    )
    val source = style.getSourceAs<GeoJsonSource>(DOT)
    if (source != null) {
        source.setGeoJson(data)
        return
    }
    style.addSource(GeoJsonSource(DOT, data))
    style.addLayer(
        CircleLayer(DOT, DOT).withProperties(
            PropertyFactory.circleColor(BLUE),
            PropertyFactory.circleRadius(6f),
            PropertyFactory.circleStrokeColor(0xFFFFFFFF.toInt()),
            PropertyFactory.circleStrokeWidth(3f),
        ),
    )
}

@SuppressLint("MissingPermission") // Checked first.
private fun showUserDot(context: Context, map: MapLibreMap, style: Style) {
    if (!AndroidEngine.hasLocationPermission(context)) return
    val component = map.locationComponent
    if (!component.isLocationComponentActivated) {
        component.activateLocationComponent(LocationComponentActivationOptions.builder(context, style).build())
    }
    component.isLocationComponentEnabled = true
    component.cameraMode = CameraMode.NONE
    component.renderMode = RenderMode.NORMAL
}

@Composable
private fun MapLifecycle(mapView: MapView) {
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    DisposableEffect(lifecycle, mapView) {
        val observer = LifecycleEventObserver { _, event ->
            when (event) {
                Lifecycle.Event.ON_START -> mapView.onStart()
                Lifecycle.Event.ON_RESUME -> mapView.onResume()
                Lifecycle.Event.ON_PAUSE -> mapView.onPause()
                Lifecycle.Event.ON_STOP -> mapView.onStop()
                Lifecycle.Event.ON_DESTROY -> mapView.onDestroy()
                else -> Unit
            }
        }
        lifecycle.addObserver(observer)
        onDispose { lifecycle.removeObserver(observer) }
    }
}
