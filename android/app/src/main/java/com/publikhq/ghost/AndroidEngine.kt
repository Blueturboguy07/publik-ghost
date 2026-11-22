package com.publikhq.ghost

import android.Manifest
import android.annotation.SuppressLint
import android.app.AppOpsManager
import android.content.Context
import android.content.pm.PackageManager
import android.location.Criteria
import android.location.Location
import android.location.LocationManager
import android.os.Build
import android.os.Process
import android.os.SystemClock
import android.provider.Settings
import androidx.core.content.ContextCompat

/** Sets a simulated location with the public test-provider API of [LocationManager]. */
class AndroidEngine(private val context: Context) : MockEngine {
    private val locations = context.getSystemService(LocationManager::class.java)

    private var lastReal: Coordinate? = null

    override fun blocker(): Blocker? = when {
        !developerOptionsOn() -> Blocker.DeveloperOptions
        !isMockApp() -> Blocker.MockApp
        !hasLocationPermission(context) -> Blocker.LocationPermission
        else -> null
    }

    override fun active(): Coordinate? = GhostService.target

    /** The newest location from Android, read only while no simulated location is set. */
    @SuppressLint("MissingPermission") // Checked first.
    override fun realLocation(): Coordinate? {
        if (GhostService.target != null || !hasLocationPermission(context)) return lastReal
        val newest = locations.getProviders(true)
            .mapNotNull { runCatching { locations.getLastKnownLocation(it) }.getOrNull() }
            .filter { Build.VERSION.SDK_INT < 31 || !it.isMock }
            .maxByOrNull { it.time }
        if (newest != null) lastReal = Coordinate(newest.latitude, newest.longitude)
        return lastReal
    }

    override fun start(target: Coordinate) {
        if (GhostService.target == null) {
            realLocation() // Keep the real location: a route can start there later.
            MockProviders.add(locations)
        }
        MockProviders.push(locations, target)
        GhostService.start(context, target)
    }

    override fun stop() {
        GhostService.stop(context)
        MockProviders.remove(locations)
    }

    /**
     * Removes test providers that nothing sends to: left by a killed process, or by a stop
     * while the app was not the mock location app (Android ignores removal then).
     */
    fun clearLeftovers() {
        if (GhostService.target == null) MockProviders.remove(locations)
    }

    private fun isMockApp(): Boolean {
        val ops = context.getSystemService(AppOpsManager::class.java)
        val mode = ops.checkOpNoThrow(AppOpsManager.OPSTR_MOCK_LOCATION, Process.myUid(), context.packageName)
        return mode == AppOpsManager.MODE_ALLOWED
    }

    private fun developerOptionsOn(): Boolean =
        Settings.Global.getInt(context.contentResolver, Settings.Global.DEVELOPMENT_SETTINGS_ENABLED, 0) != 0

    companion object {
        fun hasLocationPermission(context: Context): Boolean =
            listOf(Manifest.permission.ACCESS_FINE_LOCATION, Manifest.permission.ACCESS_COARSE_LOCATION).any {
                ContextCompat.checkSelfPermission(context, it) == PackageManager.PERMISSION_GRANTED
            }
    }
}

/** Test providers that replace GPS, network and fused locations while a location is set. */
internal object MockProviders {
    private val names = buildList {
        add(LocationManager.GPS_PROVIDER)
        add(LocationManager.NETWORK_PROVIDER)
        if (Build.VERSION.SDK_INT >= 31) add(LocationManager.FUSED_PROVIDER)
    }

    @Suppress("DEPRECATION") // The old signature works on every API level.
    fun add(manager: LocationManager) = names.forEach { name ->
        runCatching { manager.removeTestProvider(name) }
        manager.addTestProvider(
            name, false, false, false, false, true, true, true,
            Criteria.POWER_LOW, Criteria.ACCURACY_FINE,
        )
        manager.setTestProviderEnabled(name, true)
    }

    fun push(manager: LocationManager, target: Coordinate) = names.forEach { name ->
        manager.setTestProviderLocation(name, fix(name, target))
    }

    fun remove(manager: LocationManager) = names.forEach { name ->
        runCatching { manager.removeTestProvider(name) }
    }

    private fun fix(provider: String, target: Coordinate) = Location(provider).apply {
        latitude = target.latitude
        longitude = target.longitude
        accuracy = 3f
        time = System.currentTimeMillis()
        elapsedRealtimeNanos = SystemClock.elapsedRealtimeNanos()
    }
}
