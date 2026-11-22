package com.publikhq.ghost

import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch

data class Coordinate(val latitude: Double, val longitude: Double) {
    val isValid: Boolean
        get() = latitude in -90.0..90.0 && longitude in -180.0..180.0

    /** Great-circle distance in meters. */
    fun distanceTo(other: Coordinate): Double = RoutePath.distance(this, other)
}

sealed interface Phase {
    data object Idle : Phase
    data object Connecting : Phase
    data object Ready : Phase
    data class Active(val target: Coordinate) : Phase
}

/** What Android needs before the app can set a location. */
enum class Blocker { DeveloperOptions, MockApp, LocationPermission }

/** The part that talks to Android. Tests use a fake. */
interface MockEngine {
    /** The first missing item, or null when the app can set a location. */
    fun blocker(): Blocker?

    /** The location that the engine sends now, or null. */
    fun active(): Coordinate?

    /** The last real location of the phone, or null. */
    fun realLocation(): Coordinate?

    /** Starts or moves the simulated location. Throws when Android refuses. */
    fun start(target: Coordinate)

    /** Removes the simulated location. */
    fun stop()
}

data class GhostState(
    val phase: Phase = Phase.Idle,
    val message: String? = null,
    /** The technical reason, for a failure with no clear cause. */
    val detail: String? = null,
    /** The setup step to show. The app shows nothing else until it is null. */
    val setup: SetupStep? = null,
    /** The route that the phone follows now. */
    val route: RouteProgress? = null,
    /** True while the app asks for the road path. */
    val planning: Boolean = false,
    val busy: Boolean = false,
) {
    val isActive: Boolean get() = phase is Phase.Active
}

/**
 * [scope] runs the route clock. Tests pass null and call [advanceRoute] themselves.
 */
class GhostModel(
    private val engine: MockEngine,
    private val planner: RoutePlanner = OsrmPlanner(),
    private val scope: CoroutineScope? = null,
    private val now: () -> Long = System::nanoTime,
) {
    private val mutableState = MutableStateFlow(GhostState(setup = SetupStep.of(engine.blocker())))
    val state: StateFlow<GhostState> = mutableState.asStateFlow()

    private var current: GhostState
        get() = mutableState.value
        set(value) {
            mutableState.value = value
        }
    private val phase get() = current.phase
    private var routeJob: Job? = null
    private var nextRouteId = 1L

    /** Reads the setup again. Call each time the app comes back to the front. */
    fun refresh() {
        val step = SetupStep.of(engine.blocker())
        if (step != null) {
            // Android took the mock location access away: stop, and show the step again.
            cancelRoute()
            if (engine.active() != null) runCatching { engine.stop() }
            current = GhostState(setup = step)
        } else if (current.isActive && engine.active() == null) {
            fail(IllegalStateException("the location service stopped"))
        } else {
            current = current.copy(setup = null)
        }
    }

    /** Connect was pressed. The app shows the permission prompts now. */
    fun beginConnect() {
        if (phase != Phase.Idle) return
        current = GhostState(Phase.Connecting)
    }

    /** Call after the permission prompts. */
    fun finishConnect() {
        if (phase != Phase.Connecting) return
        val blocker = engine.blocker()
        current = when (blocker) {
            null -> GhostState(Phase.Ready)
            Blocker.LocationPermission -> GhostState(Phase.Idle, text("permission"), "permission: location access denied")
            else -> GhostState(setup = SetupStep.of(blocker))
        }
    }

    /** Where a route starts: the simulated location, or the real location. */
    val origin: Coordinate?
        get() = (phase as? Phase.Active)?.target ?: engine.realLocation()

    /** False when there is no start, or the place is too near for a route. */
    fun canRoute(destination: Coordinate): Boolean {
        val start = origin ?: return false
        return RoutePath.distance(start, destination) >= RoutePath.MINIMUM_DISTANCE
    }

    /** Follows the road from [origin] to [destination] at 45 mph. */
    suspend fun startRoute(destination: Coordinate) {
        if (phase == Phase.Idle || phase == Phase.Connecting || current.busy) return
        val start = origin ?: return
        cancelRoute()
        current = current.copy(busy = true, planning = true, message = null, detail = null)
        val road = try {
            planner.plan(start, destination)
        } catch (e: NoRoute) {
            current = current.copy(busy = false, planning = false, message = NO_ROUTE, detail = e.message)
            return
        }
        // The road starts and ends at the nearest street. The route starts and ends at the exact places.
        val path = RoutePath.of(listOf(start) + road + destination)
        if (path == null) {
            current = current.copy(busy = false, planning = false, message = NO_ROUTE)
            return
        }
        try {
            engine.start(start)
        } catch (e: Exception) {
            fail(e)
            return
        }
        current = GhostState(Phase.Active(start), route = RouteProgress(nextRouteId++, path))
        runRoute()
    }

    fun pauseRoute() {
        val route = current.route ?: return
        routeJob?.cancel()
        routeJob = null
        current = current.copy(route = route.copy(paused = true))
    }

    fun resumeRoute() {
        val route = current.route?.takeIf { it.paused } ?: return
        current = current.copy(route = route.copy(paused = false))
        runRoute()
    }

    /** Moves the phone along the route by [seconds] of travel and sends the new location. */
    fun advanceRoute(seconds: Double) {
        val route = current.route?.takeIf { !it.paused } ?: return
        val traveled = (route.traveled + RoutePath.SPEED * seconds).coerceAtMost(route.path.distance)
        val point = route.path.pointAt(traveled)
        try {
            engine.start(point)
        } catch (e: Exception) {
            fail(e)
            return
        }
        current = if (traveled >= route.path.distance) {
            routeJob = null
            current.copy(phase = Phase.Active(point), route = null)
        } else {
            current.copy(phase = Phase.Active(point), route = route.copy(traveled = traveled))
        }
    }

    private fun runRoute() {
        routeJob?.cancel()
        routeJob = scope?.launch {
            val interval = (RoutePath.INTERVAL * 1e9).toLong()
            var last = now()
            var next = last + interval
            while (isActive) {
                // A fixed rate: the time that an update takes does not make the next one late.
                delay(((next - now()) / 1_000_000).coerceAtLeast(1))
                val time = now()
                val elapsed = (time - last) / 1e9
                last = time
                next += interval
                if (next <= time) next = time + interval
                // After a delay the phone continues from where it is. It does not jump ahead.
                advanceRoute(elapsed.coerceAtMost(2 * RoutePath.INTERVAL))
                if (current.route == null) return@launch
            }
        }
    }

    private fun cancelRoute() {
        routeJob?.cancel()
        routeJob = null
        if (current.route != null) current = current.copy(route = null)
    }

    fun setLocation(target: Coordinate) {
        if (phase == Phase.Idle || phase == Phase.Connecting || current.busy || !target.isValid) return
        cancelRoute()
        try {
            engine.start(target)
            current = GhostState(Phase.Active(target))
        } catch (e: Exception) {
            fail(e)
        }
    }

    fun stop() {
        if (!current.isActive || current.busy) return
        cancelRoute()
        try {
            engine.stop()
            current = GhostState(Phase.Ready)
        } catch (e: Exception) {
            fail(e)
        }
    }

    private fun fail(error: Exception) {
        cancelRoute()
        runCatching { engine.stop() }
        val blocker = engine.blocker()
        val reason = error.message ?: error.javaClass.simpleName
        current = when (blocker) {
            Blocker.DeveloperOptions, Blocker.MockApp -> GhostState(setup = SetupStep.of(blocker))
            Blocker.LocationPermission -> GhostState(Phase.Idle, text("permission"), "permission: $reason")
            null -> GhostState(Phase.Idle, text("lost"), "lost: $reason")
        }
    }

    companion object {
        /** The pin counts as "on" the simulated location inside this distance. */
        const val NEAR_METERS = 5.0
        const val NO_ROUTE = "No road route there."

        fun near(a: Coordinate, b: Coordinate): Boolean = a.distanceTo(b) < NEAR_METERS

        /** The same line as the iPhone app. The gray technical line gives the reason. */
        fun text(code: String): String = "Connection lost. Connect again."
    }
}
