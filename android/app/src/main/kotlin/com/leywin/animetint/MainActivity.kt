package com.leywin.animetint

import android.app.StatusBarManager
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.graphics.drawable.Icon
import android.os.Build
import android.util.Log
import flutter.overlay.window.flutter_overlay_window.OverlayService
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.MethodChannel.Result
import org.json.JSONArray
import kotlin.text.isBlank

class MainActivity : FlutterActivity() {

    companion object {
        private const val CHANNEL = "com.leywin.animetint/tile"
        private const val SETTINGS_CHANNEL = "com.leywin.animetint/settings"
        private const val EVENTS_CHANNEL = "com.leywin.animetint/events"
        private const val LOG_TAG = "AnimeTintTile"
    }

    private var channel: MethodChannel? = null
    private var settingsChannel: MethodChannel? = null
    private var eventsChannel: EventChannel? = null
    private var overlayEventsListener: OverlayEvents.Listener? = null

    override fun onResume() {
        super.onResume()
        // Reconcile the overlay with the exclusion list when the user comes
        // back to the app; a stale hidden state must never outlive a session.
        OverlayService.refreshVisibility()
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        registerSettingsChannel(flutterEngine)
        registerEventsChannel(flutterEngine)
        channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL)
        channel?.setMethodCallHandler(object : MethodChannel.MethodCallHandler {
            override fun onMethodCall(call: MethodCall, result: Result) {
                when (call.method) {
                    "isOverlayActive" -> result.success(OverlayService.isRunning)
                    "requestTileRefresh" -> {
                        AnimeTintTileService.requestRefresh(this@MainActivity)
                        result.success(true)
                    }
                    "requestAddTile" -> {
                        result.success(requestAddTile())
                    }
                    "applyPreset" -> {
                        val args = call.arguments<Any?>() as? Map<String, Any>
                        val presetId = args?.get("presetId") as? String
                        if (presetId == null || presetId.isBlank()) {
                            result.error("INVALID_ARGUMENT", "presetId must not be empty", null)
                            return
                        }
                        applyPreset(presetId, result)
                    }
                    "getExcludedApps" -> {
                        val packages = ExcludedAppsService.loadExcludedPackages(this@MainActivity)
                        val array = JSONArray(packages.toList())
                        result.success(array.toString())
                    }
                    "getCurrentForegroundPackage" -> {
                        val prefs = getSharedPreferences(ExcludedAppsService.PREFS_NAME, Context.MODE_PRIVATE)
                        val currentPackage = prefs.getString(ExcludedAppsService.KEY_CURRENT_PACKAGE, null)
                        result.success(currentPackage)
                    }
                    "setExcludedApps" -> {
                        val args = call.arguments<Any?>() as? Map<String, Any>
                        val packagesJson = args?.get("packages") as? String
                        if (packagesJson == null) {
                            result.error("INVALID_ARGUMENT", "packages must not be null", null)
                            return
                        }
                        try {
                            val array = JSONArray(packagesJson)
                            val packages = mutableSetOf<String>()
                            for (i in 0 until array.length()) {
                                packages.add(array.getString(i))
                            }
                            ExcludedAppsService.saveExcludedPackages(this@MainActivity, packages)
                            result.success(true)
                        } catch (e: Exception) {
                            result.error("INVALID_ARGUMENT", "Invalid packages JSON", null)
                        }
                    }
                    "checkExclusionServiceEnabled" -> {
                        val enabled = ExcludedAppsService.checkServiceEnabled(this@MainActivity)
                        result.success(enabled)
                    }
                    "openExclusionSettings" -> {
                        val intent = Intent(this@MainActivity, ExclusionSettingsActivity::class.java)
                        intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        startActivity(intent)
                        result.success(true)
                    }
                    else -> result.notImplemented()
                }
            }
        })
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        channel?.setMethodCallHandler(null)
        channel = null
        settingsChannel?.setMethodCallHandler(null)
        settingsChannel = null
        overlayEventsListener?.let { OverlayEvents.remove(it) }
        overlayEventsListener = null
        eventsChannel?.setStreamHandler(null)
        eventsChannel = null
        super.cleanUpFlutterEngine(flutterEngine)
    }

    /**
     * Streams real overlay state changes to Flutter. Emits the observed state on
     * listen, and again whenever the tile or another native component finishes
     * starting or stopping the service.
     */
    private fun registerEventsChannel(flutterEngine: FlutterEngine) {
        eventsChannel = EventChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            EVENTS_CHANNEL,
        ).also { channel ->
            channel.setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    val listener = OverlayEvents.Listener { active ->
                        events?.success(
                            mapOf("type" to "overlayState", "active" to active),
                        )
                    }
                    overlayEventsListener = listener
                    OverlayEvents.add(listener)
                    events?.success(
                        mapOf(
                            "type" to "overlayState",
                            "active" to OverlayService.isRunning,
                        ),
                    )
                }

                override fun onCancel(arguments: Any?) {
                    overlayEventsListener?.let { OverlayEvents.remove(it) }
                    overlayEventsListener = null
                }
            })
        }
    }

    /**
     * Exposes the canonical native preference store to Dart. The Flutter app
     * keeps an in-memory copy and writes through this channel; the tile, the
     * overlay service and the exclusion activity read the same file directly.
     */
    private fun registerSettingsChannel(flutterEngine: FlutterEngine) {
        settingsChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            SETTINGS_CHANNEL,
        ).also { settings ->
            settings.setMethodCallHandler { call, result ->
                when (call.method) {
                    "readFilterState" ->
                        result.success(AnimeTintPrefs.readFilterState(this))
                    "writeFilterState" -> {
                        AnimeTintPrefs.writeFilterState(this, call.arguments<Any?>() as? Map<*, *>)
                        result.success(true)
                    }
                    "getOverlayEnabled" ->
                        result.success(AnimeTintPrefs.isOverlayEnabled(this))
                    "setOverlayEnabled" -> {
                        val enabled = call.argument<Boolean>("enabled") ?: false
                        AnimeTintPrefs.setOverlayEnabled(this, enabled)
                        result.success(true)
                    }
                    "writeBuiltInPresets" -> {
                        val values = call.arguments<Any?>() as? Map<*, *>
                        if (values == null) {
                            result.error("INVALID_ARGUMENT", "preset snapshot must not be null", null)
                        } else {
                            AnimeTintPrefs.writeBuiltInPresetSnapshot(
                                this,
                                org.json.JSONObject(values).toString(),
                            )
                            result.success(true)
                        }
                    }
                    else -> result.notImplemented()
                }
            }
        }
    }

    /**
     * Applies a built-in preset by ID. Native callers use the snapshot of the
     * canonical Dart definitions, so ids and values stay identical to the app.
     */
    private fun applyPreset(presetId: String, result: MethodChannel.Result) {
        val preset = BuiltInPresets.byId(this, presetId)
        if (preset == null) {
            result.success(false)
            return
        }
        OverlaySync.applyFilterState(this, preset.toFilterValues())
        result.success(true)
    }

    /**
     * Prompts the user to add the AnimeTint tile to Quick Settings.
     * Only available on Android 13 (API 33) and above. Returns true when the
     * request was dispatched, false otherwise.
     */
    private fun requestAddTile(): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) return false
        // Context.STATUS_BAR_SERVICE is a hidden constant; the typed lookup is
        // the supported API from Android 13 onwards.
        val manager = getSystemService(StatusBarManager::class.java) ?: return false
        val component = ComponentName(this, AnimeTintTileService::class.java)
        val icon = Icon.createWithResource(this, R.drawable.ic_animetint_qs)
        val label = getString(R.string.tile_label)
        try {
            manager.requestAddTileService(
                component,
                label,
                icon,
                mainExecutor,
            ) { result ->
                Log.d(LOG_TAG, "requestAddTileService result: $result")
            }
            return true
        } catch (e: Exception) {
            Log.w(LOG_TAG, "requestAddTileService failed", e)
            return false
        }
    }
}