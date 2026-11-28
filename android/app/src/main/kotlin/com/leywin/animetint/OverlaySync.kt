package com.leywin.animetint

import android.content.Context
import android.util.Log
import flutter.overlay.window.flutter_overlay_window.OverlayConstants
import flutter.overlay.window.flutter_overlay_window.OverlayService
import io.flutter.embedding.engine.FlutterEngineCache
import io.flutter.plugin.common.BasicMessageChannel
import io.flutter.plugin.common.JSONMessageCodec

/**
 * Pushes the canonical filter state to the running overlay isolate.
 *
 * Native components (tile, tile preferences) change the store directly; they
 * then call this so the overlay repaints immediately instead of waiting for the
 * Flutter app to be resumed or for the service to restart.
 */
object OverlaySync {
    private const val TAG = "OverlaySync"

    fun pushFilterState(context: Context): Boolean {
        if (!OverlayService.isRunning) return false
        val engine = FlutterEngineCache.getInstance()
            .get(OverlayConstants.CACHED_TAG) ?: return false
        val state = AnimeTintPrefs.readFilterState(context)
        if (state.isEmpty()) return false
        return try {
            val channel = BasicMessageChannel<Any>(
                engine.dartExecutor,
                OverlayConstants.MESSENGER_TAG,
                JSONMessageCodec.INSTANCE,
            )
            channel.send(state) {}
            true
        } catch (e: Exception) {
            Log.e(TAG, "Unable to push filter state to the overlay", e)
            false
        }
    }

    /** Applies stored filter values and refreshes the live overlay. */
    fun applyFilterState(context: Context, values: Map<String, Any>) {
        AnimeTintPrefs.writeFilterState(context, values)
        pushFilterState(context)
        AnimeTintTileService.requestRefresh(context)
    }
}
