package com.publikhq.ghost

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.location.LocationManager
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.PowerManager
import androidx.core.app.NotificationCompat
import androidx.core.app.ServiceCompat
import androidx.core.content.ContextCompat

/**
 * Sends the simulated location again every second, so that it stays active
 * while the app is in the background.
 */
class GhostService : Service() {
    private val handler = Handler(Looper.getMainLooper())
    private val locations by lazy { getSystemService(LocationManager::class.java) }

    private val wakeLock by lazy {
        getSystemService(PowerManager::class.java).newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "publikghost:location")
    }

    private val tick = object : Runnable {
        override fun run() {
            val current = target ?: return stopSelf()
            try {
                MockProviders.push(locations, current)
                handler.postDelayed(this, INTERVAL_MS)
            } catch (e: RuntimeException) {
                // Android took the mock location permission away. The app shows this on its next resume.
                target = null
                MockProviders.remove(locations)
                stopSelf()
            }
        }
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val type = if (Build.VERSION.SDK_INT >= 29) ServiceInfo.FOREGROUND_SERVICE_TYPE_LOCATION else 0
        ServiceCompat.startForeground(this, NOTIFICATION_ID, notification(), type)
        // The location and a route continue while the screen is off.
        if (!wakeLock.isHeld) wakeLock.acquire()
        handler.removeCallbacks(tick)
        handler.postDelayed(tick, INTERVAL_MS)
        return START_NOT_STICKY
    }

    override fun onDestroy() {
        handler.removeCallbacks(tick)
        if (wakeLock.isHeld) wakeLock.release()
        super.onDestroy()
    }

    private fun notification(): Notification {
        val channel = NotificationChannel(CHANNEL, "Location", NotificationManager.IMPORTANCE_LOW)
        getSystemService(NotificationManager::class.java).createNotificationChannel(channel)
        val open = PendingIntent.getActivity(
            this, 0, Intent(this, MainActivity::class.java), PendingIntent.FLAG_IMMUTABLE,
        )
        return NotificationCompat.Builder(this, CHANNEL)
            .setSmallIcon(R.drawable.ic_notification)
            .setContentTitle("Location set")
            .setContentIntent(open)
            .setOngoing(true)
            .build()
    }

    companion object {
        private const val CHANNEL = "location"
        private const val NOTIFICATION_ID = 1
        private const val INTERVAL_MS = 1_000L

        /** The location that the service sends, or null when it is stopped. */
        @Volatile
        var target: Coordinate? = null
            private set

        /** Starts the service for the first location. A later location only replaces the target. */
        fun start(context: Context, target: Coordinate) {
            val running = this.target != null
            this.target = target
            if (!running) ContextCompat.startForegroundService(context, Intent(context, GhostService::class.java))
        }

        fun stop(context: Context) {
            target = null
            context.stopService(Intent(context, GhostService::class.java))
        }
    }
}
