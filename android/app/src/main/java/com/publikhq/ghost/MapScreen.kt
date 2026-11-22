package com.publikhq.ghost

import android.graphics.Paint
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.animateContentSize
import androidx.compose.animation.expandHorizontally
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.shrinkHorizontally
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.WindowInsetsSides
import androidx.compose.foundation.layout.displayCutout
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.only
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.systemBars
import androidx.compose.foundation.layout.union
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.staticCompositionLocalOf
import dev.chrisbanes.haze.HazeState
import dev.chrisbanes.haze.HazeStyle
import dev.chrisbanes.haze.HazeTint
import dev.chrisbanes.haze.hazeEffect
import dev.chrisbanes.haze.hazeSource
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Shape
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.drawscope.drawIntoCanvas
import androidx.compose.ui.graphics.nativeCanvas
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.layout.boundsInRoot
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.style.LineBreak
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import java.io.IOException
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import org.json.JSONException
import org.maplibre.android.camera.CameraUpdateFactory
import org.maplibre.android.geometry.LatLng
import org.maplibre.android.geometry.LatLngBounds
import org.maplibre.android.maps.MapLibreMap

private val Chicago = Coordinate(41.8826, -87.6233)
private const val START_ZOOM = 14.0

/** System bars and camera cutouts, but not the keyboard: the bottom card stays where it is. */
@Composable
private fun safeArea(edge: WindowInsetsSides) =
    WindowInsets.systemBars.union(WindowInsets.displayCutout).only(edge + WindowInsetsSides.Horizontal)

@Composable
fun MapScreen(model: GhostModel, onConnect: () -> Unit) {
    val state by model.state.collectAsStateWithLifecycle()
    val palette = LocalPalette.current
    var center by remember { mutableStateOf(Chicago) }
    var map by remember { mutableStateOf<MapLibreMap?>(null) }
    var screenHeight by remember { mutableFloatStateOf(0f) }
    var controlsTop by remember { mutableFloatStateOf(0f) }
    // The place that the question "Route path there?" is about.
    var asking by remember { mutableStateOf<Coordinate?>(null) }
    val focus = LocalFocusManager.current
    val scope = rememberCoroutineScope()
    val density = LocalDensity.current

    // The pin is green when it is on the simulated location.
    val pinIsActive = (state.phase as? Phase.Active)?.let { GhostModel.near(it.target, center) } ?: false

    // The question is about one place. It goes away when the map moves.
    LaunchedEffect(center) {
        asking?.let { if (!GhostModel.near(it, center)) asking = null }
    }
    // Move the map so that the full route shows.
    LaunchedEffect(state.route?.id) {
        val route = state.route ?: return@LaunchedEffect
        val bounds = LatLngBounds.Builder()
            .includes(route.path.coordinates.map { LatLng(it.latitude, it.longitude) })
            .build()
        val side = with(density) { 60.dp.roundToPx() }
        val top = with(density) { 140.dp.roundToPx() }
        val bottom = with(density) { 220.dp.roundToPx() }
        map?.animateCamera(CameraUpdateFactory.newLatLngBounds(bounds, side, top, side, bottom), 600)
    }

    val haze = remember { HazeState() }
    CompositionLocalProvider(LocalHaze provides haze) {
    Box(Modifier.fillMaxSize().onGloballyPositioned { screenHeight = it.size.height.toFloat() }) {
        Box(Modifier.fillMaxSize().hazeSource(haze)) {
        GhostMap(
            start = Chicago,
            zoom = START_ZOOM,
            dark = palette.dark,
            showUser = state.phase != Phase.Idle && state.phase != Phase.Connecting,
            route = state.route?.path?.coordinates,
            routePoint = state.route?.point,
            attributionBottom = (screenHeight - controlsTop).toInt(),
            onReady = { map = it },
            onCenter = { center = it },
            onTap = { focus.clearFocus() },
        )
        }
        if (state.route == null) CenterPin(pinIsActive, Modifier.align(Alignment.Center))
        SearchBar(
            near = center,
            onPick = { place ->
                focus.clearFocus()
                val target = LatLng(place.coordinate.latitude, place.coordinate.longitude)
                map?.animateCamera(CameraUpdateFactory.newLatLngZoom(target, START_ZOOM), 600)
            },
            modifier = Modifier.align(Alignment.TopCenter),
        )
        Controls(
            state = state,
            pinIsActive = pinIsActive,
            asking = asking != null,
            onConnect = onConnect,
            onSet = {
                val place = center
                if (model.canRoute(place)) asking = place else model.setLocation(place)
            },
            onRoute = {
                val place = asking
                if (place != null) {
                    scope.launch {
                        model.startRoute(place)
                        asking = null
                    }
                }
            },
            onSkip = {
                val place = asking
                asking = null
                if (place != null) model.setLocation(place)
            },
            onPause = { if (state.route?.paused == true) model.resumeRoute() else model.pauseRoute() },
            onStop = model::stop,
            modifier = Modifier
                .align(Alignment.BottomCenter)
                .onGloballyPositioned { controlsTop = it.boundsInRoot().top },
        )
    }
    }
}

@Composable
private fun SearchBar(near: Coordinate, onPick: (Place) -> Unit, modifier: Modifier) {
    var query by rememberSaveable { mutableStateOf("") }
    var results by remember { mutableStateOf(emptyList<Place>()) }
    var focused by remember { mutableStateOf(false) }
    val currentNear by rememberUpdatedState(near)
    val palette = LocalPalette.current

    LaunchedEffect(query) {
        if (query.isBlank()) {
            results = emptyList()
            return@LaunchedEffect
        }
        delay(300) // Wait for a pause in typing.
        try {
            results = PlaceSearch.search(query, currentNear)
        } catch (e: IOException) {
            // Keep the old suggestions when the network fails.
        } catch (e: JSONException) {
        }
    }

    fun pick(place: Place) {
        query = ""
        onPick(place)
    }

    Column(
        modifier
            .windowInsetsPadding(safeArea(WindowInsetsSides.Top))
            .padding(horizontal = 16.dp)
            .padding(top = 8.dp),
        verticalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        BasicTextField(
            value = query,
            onValueChange = { query = it },
            singleLine = true,
            textStyle = TextStyle(fontSize = 17.sp, color = palette.primary),
            cursorBrush = SolidColor(palette.blue),
            keyboardOptions = KeyboardOptions(autoCorrectEnabled = false, imeAction = ImeAction.Search),
            keyboardActions = KeyboardActions(onSearch = { results.firstOrNull()?.let(::pick) }),
            modifier = Modifier
                .fillMaxWidth()
                .height(48.dp)
                .floating(CircleShape)
                .onFocusChanged { focused = it.isFocused },
            decorationBox = { field ->
                Row(
                    Modifier.padding(start = 14.dp, end = 4.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    Icon(
                        painterResource(R.drawable.ic_search), null,
                        tint = palette.secondary, modifier = Modifier.size(20.dp),
                    )
                    Box(Modifier.weight(1f)) {
                        if (query.isEmpty()) Text("Search", fontSize = 17.sp, color = palette.tertiary, maxLines = 1)
                        field()
                    }
                    if (query.isNotEmpty()) {
                        Box(
                            Modifier.size(40.dp).clip(CircleShape).clickable { query = "" },
                            contentAlignment = Alignment.Center,
                        ) {
                            Icon(
                                painterResource(R.drawable.ic_clear), "Clear search",
                                tint = palette.tertiary, modifier = Modifier.size(18.dp),
                            )
                        }
                    }
                }
            },
        )

        if (focused && results.isNotEmpty()) {
            Column(Modifier.fillMaxWidth().floating(Shapes.card).padding(vertical = 6.dp)) {
                results.forEachIndexed { index, place ->
                    Column(
                        Modifier
                            .fillMaxWidth()
                            .clickable { pick(place) }
                            .padding(horizontal = 16.dp, vertical = 10.dp),
                        verticalArrangement = Arrangement.spacedBy(2.dp),
                    ) {
                        Text(
                            place.title, fontSize = 17.sp, color = palette.primary,
                            maxLines = 1, overflow = TextOverflow.Ellipsis,
                        )
                        if (place.subtitle.isNotEmpty()) {
                            Text(
                                place.subtitle, fontSize = 13.sp, color = palette.secondary,
                                maxLines = 1, overflow = TextOverflow.Ellipsis,
                            )
                        }
                    }
                    if (index < results.lastIndex) {
                        HorizontalDivider(Modifier.padding(start = 16.dp), 0.5.dp, palette.separator)
                    }
                }
            }
        }
    }
}

@Composable
private fun Controls(
    state: GhostState,
    pinIsActive: Boolean,
    asking: Boolean,
    onConnect: () -> Unit,
    onSet: () -> Unit,
    onRoute: () -> Unit,
    onSkip: () -> Unit,
    onPause: () -> Unit,
    onStop: () -> Unit,
    modifier: Modifier,
) {
    val palette = LocalPalette.current
    val route = state.route
    Column(
        modifier
            .windowInsetsPadding(safeArea(WindowInsetsSides.Bottom))
            .padding(horizontal = 16.dp)
            .padding(bottom = 8.dp)
            .fillMaxWidth()
            .floating(Shapes.card)
            .padding(16.dp)
            .animateContentSize(),
        verticalArrangement = Arrangement.spacedBy(12.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        state.message?.let {
            Text(
                it, fontSize = 13.sp, color = palette.secondary, textAlign = TextAlign.Center,
                style = TextStyle(lineBreak = LineBreak.Heading), // Even lines, no lone last word.
            )
        }
        state.detail?.let {
            Text(
                it, fontSize = 11.sp, fontFamily = FontFamily.Monospace, color = palette.tertiary,
                textAlign = TextAlign.Center, maxLines = 4, overflow = TextOverflow.Ellipsis,
            )
        }
        when {
            route != null -> {
                Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Text(
                            route.summary, fontSize = 17.sp, fontWeight = FontWeight.SemiBold, color = palette.primary,
                            style = TextStyle(fontFeatureSettings = "tnum"), modifier = Modifier.weight(1f),
                        )
                        Text(if (route.paused) "Paused" else "45 mph", fontSize = 15.sp, color = palette.secondary)
                    }
                    Box(Modifier.fillMaxWidth().height(4.dp).clip(CircleShape).background(palette.fill)) {
                        Box(
                            Modifier.fillMaxWidth(route.fraction.toFloat().coerceIn(0f, 1f)).height(4.dp)
                                .clip(CircleShape).background(palette.blue),
                        )
                    }
                }
                Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    GhostButton(if (route.paused) "Resume" else "Pause", onPause, Modifier.weight(1f))
                    GhostButton("Stop", onStop, Modifier.width(96.dp), filled = false, enabled = !state.busy)
                }
            }
            asking -> {
                Question("Route path there?")
                Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    GhostButton("Route", onRoute, Modifier.weight(1f), enabled = !state.busy, working = state.planning)
                    GhostButton("Skip", onSkip, Modifier.width(96.dp), filled = false, enabled = !state.busy)
                }
            }
            else -> {
                if (pinIsActive) Question("Route somewhere new?")
                Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    when (state.phase) {
                        Phase.Idle -> GhostButton("Connect", onConnect, Modifier.weight(1f))
                        Phase.Connecting ->
                            GhostButton("Connecting", {}, Modifier.weight(1f), enabled = false, working = true)
                        else -> GhostButton(
                            text = if (pinIsActive) "Location set" else "Set location",
                            onClick = onSet,
                            modifier = Modifier.weight(1f),
                            color = if (pinIsActive) palette.green else palette.blue,
                            enabled = !pinIsActive && !state.busy,
                        )
                    }
                    AnimatedVisibility(
                        visible = state.isActive,
                        enter = fadeIn() + expandHorizontally(),
                        exit = fadeOut() + shrinkHorizontally(),
                    ) {
                        GhostButton("Stop", onStop, Modifier.width(96.dp), filled = false, enabled = !state.busy)
                    }
                }
            }
        }
    }
}

@Composable
private fun Question(text: String) {
    Text(
        text, fontSize = 17.sp, fontWeight = FontWeight.SemiBold, color = LocalPalette.current.primary,
        textAlign = TextAlign.Center, modifier = Modifier.fillMaxWidth(),
    )
}

/** [working] shows a spinner in place of the text. */
@Composable
fun GhostButton(
    text: String,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    color: Color = LocalPalette.current.blue,
    filled: Boolean = true,
    enabled: Boolean = true,
    working: Boolean = false,
) {
    val palette = LocalPalette.current
    val background by animateColorAsState(if (filled) color else palette.fill, label = "button")
    Box(
        modifier
            .height(52.dp)
            .alpha(if (enabled || color == palette.green) 1f else 0.6f)
            .clip(Shapes.button)
            .background(background)
            .clickable(enabled = enabled && !working, role = Role.Button, onClick = onClick)
            .semantics { if (working) contentDescription = text },
        contentAlignment = Alignment.Center,
    ) {
        if (working) {
            CircularProgressIndicator(Modifier.size(22.dp), color = Color.White, strokeWidth = 2.5.dp)
        } else {
            Text(
                text, color = if (filled) Color.White else palette.primary,
                fontSize = 17.sp, fontWeight = FontWeight.SemiBold, maxLines = 1,
            )
        }
    }
}

/** The pin stays at the screen center. The user moves the map below it. */
@Composable
private fun CenterPin(active: Boolean, modifier: Modifier) {
    val palette = LocalPalette.current
    val color by animateColorAsState(if (active) palette.green else palette.blue, label = "pin")
    // The tip of the pin is the screen center.
    Canvas(modifier.offset(y = (-20).dp).size(width = 24.dp, height = 40.dp)) {
        val radius = 10.dp.toPx()
        val stem = 3.dp.toPx()
        val x = size.width / 2
        val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            this.color = color.toArgb()
            strokeWidth = stem
            strokeCap = Paint.Cap.ROUND
            setShadowLayer(4.dp.toPx(), 0f, 2.dp.toPx(), 0x40000000)
        }
        drawIntoCanvas {
            it.nativeCanvas.drawLine(x, radius * 2, x, size.height - stem / 2, paint)
            it.nativeCanvas.drawCircle(x, radius + 1.dp.toPx(), radius, paint)
        }
    }
}

/** The map that the glass panels blur. */
private val LocalHaze = staticCompositionLocalOf<HazeState?> { null }

/** A glass surface with a soft shadow, like the iOS material: it blurs the map behind it. */
@Composable
private fun Modifier.floating(shape: Shape): Modifier {
    val palette = LocalPalette.current
    val haze = LocalHaze.current
    val shadowed = this.shadow(10.dp, shape, ambientColor = palette.shadow, spotColor = palette.shadow).clip(shape)
    if (haze == null) return shadowed.background(palette.material)
    return shadowed.hazeEffect(
        haze,
        HazeStyle(
            backgroundColor = palette.card,
            tints = listOf(HazeTint(palette.glass)),
            blurRadius = 28.dp,
            noiseFactor = 0f,
            fallbackTint = HazeTint(palette.material),
        ),
    )
}
