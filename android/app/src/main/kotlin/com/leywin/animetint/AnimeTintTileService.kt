package com.leywin.animetint

import android.annotation.SuppressLint
import android.app.PendingIntent
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.graphics.drawable.Icon
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.service.quicksettings.Tile
import android.service.quicksettings.TileService
import android.util.Log
import flutter.overlay.window.flutter_overlay_window.OverlayService

/**
 * Quick Settings tile that toggles the AnimeTint overlay.
 *
 * The rendered state always comes from [OverlayService.isRunning] — the actual
 * native overlay state — not from the last requested value or a cached
 * preference. After a tap the tile waits for the service to settle before
 * re-rendering, so it never shows ACTIVE for an overlay that failed to start.
 */
class AnimeTintTileService : TileService() {

    companion object {
        private const val TAG = "AnimeTintTile"
        private const val CONFIRM_INTERVAL_MS = 150L
        private const val CONFIRM_ATTEMPTS = 12

        /** Re-read the real overlay state on the next tile render. */
        fun requestRefresh(context: Context) {
            try {
                TileService.requestListeningState(context, component(context))
            } catch (e: Exception) {
                Log.w(TAG, "requestListeningState failed", e)
            }
        }

        fun component(context: Context): ComponentName =
            ComponentName(context, AnimeTintTileService::class.java)
    }

    private val handler = Handler(Looper.getMainLooper())

    override fun onStartListening() {
        super.onStartListening()
        renderState()
    }

    override fun onStopListening() {
        handler.removeCallbacksAndMessages(null)
        super.onStopListening()
    }

    override fun onClick() {
        super.onClick()

        val requested = OverlayControls.toggle(this)
        if (requested == null) {
            // Either the permission is missing (OverlayControls.start already
            // sent the user to the settings screen) or the tap is part of a
            // burst; re-render whatever is actually running.
            renderState()
            collapsePanel()
            return
        }

        confirmState(requested, CONFIRM_ATTEMPTS)
        collapsePanel()
    }

    /**
     * Waits until [OverlayService.isRunning] matches the requested state, then
     * repaints the tile and notifies Flutter. Bounded so a failed start cannot
     * leave a pending callback behind.
     */
    private fun confirmState(target: Boolean, attemptsLeft: Int) {
        handler.postDelayed({
            val actual = OverlayService.isRunning
            if (actual == target || attemptsLeft <= 0) {
                renderState()
                OverlayEvents.notifyStateChanged(actual)
                requestRefresh(this)
            } else {
                confirmState(target, attemptsLeft - 1)
            }
        }, CONFIRM_INTERVAL_MS)
    }

    @SuppressLint("StartActivityAndCollapseDeprecated")
    private fun collapsePanel() {
        try {
            val intent = Intent(this, TileCollapseActivity::class.java)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
                // Android 14+ forbids the Intent overload and requires a
                // PendingIntent.
                val pending = PendingIntent.getActivity(
                    this,
                    0,
                    intent,
                    PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
                )
                startActivityAndCollapse(pending)
            } else {
                @Suppress("DEPRECATION")
                startActivityAndCollapse(intent)
            }
        } catch (e: Exception) {
            Log.w(TAG, "Unable to collapse Quick Settings panel", e)
        }
    }

    private fun renderState() {
        val tile: Tile = qsTile ?: return
        val active = OverlayService.isRunning
        // The icon's alpha channel is tinted by Quick Settings, so one
        // monochrome drawable is correct in both states.
        tile.icon = Icon.createWithResource(this, R.drawable.ic_animetint_qs)
        tile.state = if (active) Tile.STATE_ACTIVE else Tile.STATE_INACTIVE
        tile.label = getString(R.string.tile_label)
        tile.updateTile()
    }
}
