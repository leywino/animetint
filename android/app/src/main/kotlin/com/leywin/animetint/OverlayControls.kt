package com.leywin.animetint

import android.content.Context
import android.content.Intent
import android.os.Build
import android.os.SystemClock
import android.provider.Settings
import android.util.Log
import flutter.overlay.window.flutter_overlay_window.OverlayService
import flutter.overlay.window.flutter_overlay_window.WindowSetup

/**
 * Starts, stops and toggles the overlay from native components (Quick Settings
 * tile, tile preferences) with one shared configuration.
 *
 * Toggles issued within a short window of each other are dropped, because the
 * service starts and stops asynchronously and a second tap would otherwise act
 * on a stale flag.
 */
object OverlayControls {
    private const val TAG = "OverlayControls"
    private const val TOGGLE_GUARD_MS = 600L

    private var lastToggleAt = 0L

    fun isActive(): Boolean = OverlayService.isRunning

    /** Returns false when the overlay permission is missing or the start failed. */
    fun start(context: Context): Boolean {
        if (!Settings.canDrawOverlays(context)) return false
        if (OverlayService.isRunning) return true

        val setup = WindowSetup.getInstance()
        setup.setWidth(-1) // WindowSize.matchParent
        setup.setHeight(-1999) // WindowSize.fullCover
        setup.setEnableDrag(false)
        setup.setFlag("clickThrough")
        setup.setOverlayTitle("AnimeTint")
        setup.setOverlayContent("Screen filter active")
        setup.setPositionGravity("none")
        setup.setNotificationVisibility("visibilityPublic")
        setup.setNotificationIcon(null)

        val intent = Intent(context, OverlayService::class.java)
        intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        intent.addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP)
        val started = try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                context.startForegroundService(intent)
            } else {
                context.startService(intent)
            }
            true
        } catch (e: Exception) {
            Log.e(TAG, "Failed to start overlay service", e)
            false
        }
        if (started) {
            AnimeTintPrefs.setOverlayEnabled(context, true)
        }
        return started
    }

    fun stop(context: Context): Boolean {
        val stopped = try {
            context.stopService(Intent(context, OverlayService::class.java))
        } catch (e: Exception) {
            Log.e(TAG, "Failed to stop overlay service", e)
            false
        }
        if (stopped) {
            AnimeTintPrefs.setOverlayEnabled(context, false)
        }
        return stopped
    }

    /**
     * Flips the current state. Returns the requested state, or null when the
     * tap was dropped by the guard or the permission is missing.
     */
    fun toggle(context: Context): Boolean? {
        val now = SystemClock.elapsedRealtime()
        if (now - lastToggleAt < TOGGLE_GUARD_MS) return null
        lastToggleAt = now
        return if (isActive()) {
            if (stop(context)) false else null
        } else {
            if (start(context)) true else null
        }
    }
}
