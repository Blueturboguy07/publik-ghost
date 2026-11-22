package com.publikhq.ghost

import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class FakeEngine(var blocker: Blocker? = null, var real: Coordinate? = null) : MockEngine {
    var running: Coordinate? = null
    var failStart = false
    var failStop = false
    val sets = mutableListOf<Coordinate>()
    var stops = 0

    override fun blocker() = blocker
    override fun active() = running
    override fun realLocation() = real

    override fun start(target: Coordinate) {
        if (failStart) throw IllegalStateException("refused")
        sets += target
        running = target
    }

    override fun stop() {
        stops++
        running = null
        if (failStop) throw IllegalStateException("refused")
    }
}

/** A model that is connected. */
fun connected(engine: FakeEngine, planner: RoutePlanner = RoutePlanner { _, _ -> emptyList() }): GhostModel =
    GhostModel(engine, planner).also {
        it.beginConnect()
        it.finishConnect()
    }

class GhostModelTest {
    private val loop = Coordinate(41.8826, -87.6233)

    @Test
    fun startsIdleWithOnlyConnect() {
        val model = GhostModel(FakeEngine())
        assertEquals(GhostState(Phase.Idle), model.state.value)
    }

    @Test
    fun connectSetStop() {
        val engine = FakeEngine()
        val model = GhostModel(engine)

        model.beginConnect()
        assertEquals(Phase.Connecting, model.state.value.phase)
        model.finishConnect()
        assertEquals(GhostState(Phase.Ready), model.state.value)

        model.setLocation(loop)
        assertEquals(GhostState(Phase.Active(loop)), model.state.value)
        assertEquals(loop, engine.running)

        model.stop()
        assertEquals(GhostState(Phase.Ready), model.state.value)
        assertNull(engine.running)
        assertEquals(1, engine.stops)
    }

    @Test
    fun setDoesNothingBeforeConnect() {
        val engine = FakeEngine()
        val model = GhostModel(engine)
        model.setLocation(loop)
        model.beginConnect()
        model.setLocation(loop)
        assertEquals(Phase.Connecting, model.state.value.phase)
        assertTrue(engine.sets.isEmpty())
    }

    @Test
    fun deniedLocationPermissionShowsTheIphoneLineAndTheReason() {
        val engine = FakeEngine(Blocker.LocationPermission)
        val model = GhostModel(engine)
        assertNull(model.state.value.setup) // The permission is not a setup step.
        model.beginConnect()
        model.finishConnect()
        assertEquals(
            GhostState(Phase.Idle, "Connection lost. Connect again.", "permission: location access denied"),
            model.state.value,
        )

        engine.blocker = null
        model.beginConnect()
        model.finishConnect()
        assertEquals(GhostState(Phase.Ready), model.state.value)
    }

    @Test
    fun stopWhenNothingIsActiveDoesNothing() {
        val engine = FakeEngine()
        val model = connected(engine)
        model.stop()
        assertEquals(Phase.Ready, model.state.value.phase)
        assertEquals(0, engine.stops)
    }

    @Test
    fun failureShowsOneInstructionAndTheTechnicalReason() {
        val engine = FakeEngine()
        val model = connected(engine)
        engine.failStart = true
        model.setLocation(loop)
        assertEquals(
            GhostState(Phase.Idle, "Connection lost. Connect again.", "lost: refused"),
            model.state.value,
        )
        assertEquals(1, engine.stops) // The engine is cleaned up.
    }

    @Test
    fun stopFailureReturnsToIdle() {
        val engine = FakeEngine()
        val model = connected(engine)
        model.setLocation(loop)
        engine.failStop = true
        model.stop()
        assertEquals(Phase.Idle, model.state.value.phase)
        assertEquals("Connection lost. Connect again.", model.state.value.message)
    }

    @Test
    fun movingAnActiveLocationSendsTheNewPlace() {
        val engine = FakeEngine()
        val model = connected(engine)
        val next = Coordinate(48.8584, 2.2945)
        model.setLocation(loop)
        model.setLocation(next)
        assertEquals(Phase.Active(next), model.state.value.phase)
        assertEquals(listOf(loop, next), engine.sets)
    }

    @Test
    fun invalidCoordinatesAreIgnored() {
        val engine = FakeEngine()
        val model = connected(engine)
        listOf(
            Coordinate(Double.NaN, 0.0),
            Coordinate(0.0, Double.POSITIVE_INFINITY),
            Coordinate(90.1, 0.0),
            Coordinate(-90.1, 0.0),
            Coordinate(0.0, 180.1),
            Coordinate(0.0, -180.1),
        ).forEach { model.setLocation(it) }
        assertEquals(Phase.Ready, model.state.value.phase)
        assertTrue(engine.sets.isEmpty())

        model.setLocation(Coordinate(-90.0, 180.0))
        assertEquals(Phase.Active(Coordinate(-90.0, 180.0)), model.state.value.phase)
    }

    @Test
    fun serviceThatEndedReturnsToIdle() {
        val engine = FakeEngine()
        val model = connected(engine)
        model.setLocation(loop)
        engine.running = null
        model.refresh()
        assertEquals(Phase.Idle, model.state.value.phase)
        assertEquals("Connection lost. Connect again.", model.state.value.message)
    }

    @Test
    fun pinIsOnTheLocationInsideFiveMeters() {
        // 0.00001 degrees of latitude is about 1.11 m.
        assertTrue(GhostModel.near(loop, loop.copy(latitude = loop.latitude + 0.00004)))
        assertFalse(GhostModel.near(loop, loop.copy(latitude = loop.latitude + 0.00005)))
        assertEquals(111_195.0, Coordinate(0.0, 0.0).distanceTo(Coordinate(1.0, 0.0)), 1.0)
    }
}

class SetupTest {
    @Test
    fun missingDeveloperOptionsShowsOnlyThatStep() {
        val engine = FakeEngine(Blocker.DeveloperOptions)
        val model = GhostModel(engine)
        assertEquals(SetupStep.DeveloperOptions, model.state.value.setup)
        // Nothing works behind the gate.
        model.beginConnect()
        model.finishConnect()
        assertEquals(SetupStep.DeveloperOptions, model.state.value.setup)
        assertTrue(engine.sets.isEmpty())
    }

    @Test
    fun eachStepEndsWhenAndroidReportsIt() {
        val engine = FakeEngine(Blocker.DeveloperOptions)
        val model = GhostModel(engine)
        engine.blocker = Blocker.MockApp // The person turned on Developer options and came back.
        model.refresh()
        assertEquals(SetupStep.MockApp, model.state.value.setup)
        engine.blocker = null
        model.refresh()
        assertEquals(GhostState(Phase.Idle), model.state.value)
    }

    @Test
    fun mockAppStepReturnsWhenAndroidTakesTheAccessAway() {
        val engine = FakeEngine()
        val model = connected(engine)
        model.setLocation(Coordinate(41.0, -87.0))
        engine.blocker = Blocker.MockApp
        model.refresh()
        assertEquals(GhostState(setup = SetupStep.MockApp), model.state.value)
        assertNull(engine.running)
    }

    @Test
    fun mockAppStepReturnsWhenASetFails() {
        val engine = FakeEngine()
        val model = connected(engine)
        engine.failStart = true
        engine.blocker = Blocker.MockApp
        model.setLocation(Coordinate(41.0, -87.0))
        assertEquals(GhostState(setup = SetupStep.MockApp), model.state.value)
    }

    @Test
    fun eachStepNamesThreePlacesAndShowsThemInTheGuide() {
        for (step in SetupStep.entries) {
            assertEquals(3, step.path.size)
            assertEquals(3, step.pages.size) // Three screens, as in the iPhone guide.
            // The guide shows each place of the path line.
            val shown = step.pages.flatMap { listOf(it.title, it.row) }
            assertTrue(step.path.all { it in shown })
            assertEquals("Settings", step.pages.first().title)
            assertTrue(step.title.isNotEmpty())
        }
    }
}
