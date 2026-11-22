package com.publikhq.ghost

import android.Manifest
import android.app.Application
import android.content.ActivityNotFoundException
import android.content.Intent
import android.graphics.Color
import android.os.Build
import android.os.Bundle
import android.provider.Settings
import androidx.activity.ComponentActivity
import androidx.activity.SystemBarStyle
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.result.contract.ActivityResultContracts.RequestMultiplePermissions
import androidx.compose.animation.Crossfade
import androidx.compose.material3.LocalTextStyle
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.getValue
import androidx.compose.ui.text.TextStyle
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import org.maplibre.android.MapLibre

/** Keeps one model for the life of the process, so a route continues without the screen. */
class GhostApp : Application() {
    val engine by lazy { AndroidEngine(this) }
    val model by lazy {
        GhostModel(engine, scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate))
    }
}

class MainActivity : ComponentActivity() {
    private val app get() = application as GhostApp
    private val permissions = registerForActivityResult(RequestMultiplePermissions()) { app.model.finishConnect() }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val bars = SystemBarStyle.auto(Color.TRANSPARENT, Color.TRANSPARENT)
        enableEdgeToEdge(statusBarStyle = bars, navigationBarStyle = bars)
        MapLibre.getInstance(this)
        val model = app.model
        setContent {
            GhostTheme {
                // Plain system text, like iOS: no Material letter spacing or tall line height.
                CompositionLocalProvider(LocalTextStyle provides TextStyle.Default) {
                    val state by model.state.collectAsStateWithLifecycle()
                    // The app shows only the setup step until setup is complete.
                    Crossfade(state.setup, label = "setup") { step ->
                        if (step != null) {
                            SetupScreen(step, onOpenSettings = { openSettings(step) })
                        } else {
                            MapScreen(model, onConnect = ::connect)
                        }
                    }
                }
            }
        }
    }

    override fun onResume() {
        super.onResume()
        // Android ignores removal while the app is not the mock location app, so clean up on each return.
        app.engine.clearLeftovers()
        app.model.refresh() // The person can come back from Settings with a step done.
    }

    private fun connect() {
        app.model.beginConnect()
        val wanted = buildList {
            add(Manifest.permission.ACCESS_FINE_LOCATION)
            add(Manifest.permission.ACCESS_COARSE_LOCATION)
            if (Build.VERSION.SDK_INT >= 33) add(Manifest.permission.POST_NOTIFICATIONS)
        }
        permissions.launch(wanted.toTypedArray())
    }

    private fun openSettings(step: SetupStep) {
        val exact = when (step) {
            SetupStep.DeveloperOptions -> Settings.ACTION_DEVICE_INFO_SETTINGS
            SetupStep.MockApp -> Settings.ACTION_APPLICATION_DEVELOPMENT_SETTINGS
        }
        for (action in listOf(exact, Settings.ACTION_SETTINGS)) {
            try {
                startActivity(Intent(action))
                return
            } catch (e: ActivityNotFoundException) {
                // Try the main Settings screen. The path line still tells the person where to go.
            }
        }
    }
}
