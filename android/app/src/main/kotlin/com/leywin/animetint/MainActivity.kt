package com.leywin.animetint

import android.app.StatusBarManager
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.graphics.drawable.Icon
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.util.Log
import flutter.overlay.window.flutter_overlay_window.OverlayService
import flutter.overlay.window.flutter_overlay_window.WindowSetup
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.MethodChannel.Result
import org.json.JSONArray
import org.json.JSONObject
import kotlin.text.isBlank

class MainActivity : FlutterActivity() {

    companion object {
        private const val CHANNEL = "com.leywin.animetint/tile"
        private const val SETTINGS_CHANNEL = "com.leywin.animetint/settings"
        private const val LOG_TAG = "AnimeTintTile"
    }

    private var channel: MethodChannel? = null
    private var settingsChannel: MethodChannel? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        registerSettingsChannel(flutterEngine)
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
        super.cleanUpFlutterEngine(flutterEngine)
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
                    else -> result.notImplemented()
                }
            }
        }
    }

    /**
     * Applies a preset by ID from the Quick Settings tile.
     * Stops the overlay if running, applies the preset settings, then restarts the overlay.
     */
    private fun applyPreset(presetId: String, result: MethodChannel.Result) {

        // Map of built-in preset IDs to their filter values
        val presetMap = mapOf(
            "cinematic" to jsonObject(
                tintColor = 0xFFFFB74D,
                tintIntensity = 0.18,
                noiseIntensity = 0.12,
                grainScale = 1.2,
                animateGrain = true,
                grainBlend = 1, // overlay
                vignetteIntensity = 0.25
            ),
            "noir" to jsonObject(
                tintColor = 0xFF000000,
                tintIntensity = 0.25,
                noiseIntensity = 0.20,
                grainScale = 1.5,
                animateGrain = true,
                grainBlend = 0, // softLight
                vignetteIntensity = 0.40
            ),
            "vintage" to jsonObject(
                tintColor = 0xFFF0C48A,
                tintIntensity = 0.12,
                noiseIntensity = 0.15,
                grainScale = 1.0,
                animateGrain = true,
                grainBlend = 2, // multiply
                vignetteIntensity = 0.30
            ),
            "warm" to jsonObject(
                tintColor = 0xFFFF9933,
                tintIntensity = 0.10,
                noiseIntensity = 0.05,
                grainScale = 0.8,
                animateGrain = false,
                grainBlend = 0, // softLight
                vignetteIntensity = 0.15
            ),
            "cool" to jsonObject(
                tintColor = 0xFF64B5F6,
                tintIntensity = 0.10,
                noiseIntensity = 0.05,
                grainScale = 0.8,
                animateGrain = false,
                grainBlend = 3, // screen
                vignetteIntensity = 0.10
            )
        )

        val presetJson = presetMap[presetId]
        if (presetJson == null) {
            // Check if it's a custom preset - for those we need to load from SharedPreferences
            // For now, return false to indicate failure for custom presets
            result.success(false)
            return
        }

        val wasRunning = OverlayService.isRunning
        if (wasRunning) {
            // Stop the overlay first
            stopOverlay()
        }

        // Apply the preset to SharedPreferences (will be picked up by overlay on restart)
        applyPresetToPrefs(presetJson)

        // Restart overlay if it was running
        if (wasRunning) {
            // Give it a moment to fully stop, then restart
            Handler(Looper.getMainLooper()).postDelayed({ startOverlay() }, 500)
        }

        // Refresh the tile to reflect the new state
        AnimeTintTileService.requestRefresh(this)

        result.success(true)
    }

    private fun jsonObject(
        tintColor: Long,
        tintIntensity: Double,
        noiseIntensity: Double,
        grainScale: Double,
        animateGrain: Boolean,
        grainBlend: Int,
        vignetteIntensity: Double
    ): JSONObject {
        return JSONObject().apply {
            put("tintColor", tintColor)
            put("tintIntensity", tintIntensity)
            put("noiseIntensity", noiseIntensity)
            put("grainScale", grainScale)
            put("animateGrain", animateGrain)
            put("grainBlend", grainBlend)
            put("vignetteIntensity", vignetteIntensity)
        }
    }

    @Suppress("UNUSED_PARAMETER")
    private fun intValue(json: JSONObject, key: String): Int = json.getLong(key).toInt()

    @Suppress("UNUSED_PARAMETER")
    private fun floatValue(json: JSONObject, key: String): Float = json.getDouble(key).toFloat()

    @Suppress("UNUSED_PARAMETER")
    private fun boolValue(json: JSONObject, key: String): Boolean = json.getBoolean(key)

    private fun applyPresetToPrefs(presetJson: JSONObject) {
        val prefs = getSharedPreferences("animetint_prefs", Context.MODE_PRIVATE)
        val editor = prefs.edit()
        editor.putInt("tint_color", intValue(presetJson, "tintColor"))
        editor.putFloat("tint_intensity", floatValue(presetJson, "tintIntensity"))
        editor.putFloat("noise_intensity", floatValue(presetJson, "noiseIntensity"))
        editor.putFloat("grain_scale", floatValue(presetJson, "grainScale"))
        editor.putBoolean("animate_grain", boolValue(presetJson, "animateGrain"))
        editor.putInt("grain_blend", intValue(presetJson, "grainBlend"))
        editor.putFloat("vignette_intensity", floatValue(presetJson, "vignetteIntensity"))
        editor.apply()
    }

    private fun startOverlay() {
        if (!Settings.canDrawOverlays(this)) {
            return
        }

        val setup = WindowSetup.getInstance()
        setup.setWidth(-1)
        setup.setHeight(-1999)
        setup.setEnableDrag(false)
        setup.setFlag("clickThrough")
        setup.setOverlayTitle("AnimeTint")
        setup.setOverlayContent("Screen filter active")
        setup.setPositionGravity("none")
        setup.setNotificationVisibility("visibilityPublic")
        setup.setNotificationIcon(null)

        val intent = Intent(this, OverlayService::class.java)
        intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        intent.addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP)
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                startForegroundService(intent)
            } else {
                startService(intent)
            }
        } catch (e: Exception) {
            Log.e(LOG_TAG, "Failed to start overlay service", e)
        }
    }

    private fun stopOverlay() {
        val intent = Intent(this, OverlayService::class.java)
        try {
            stopService(intent)
        } catch (e: Exception) {
            Log.e(LOG_TAG, "Failed to stop overlay service", e)
        }
    }

    /**
     * Prompts the user to add the AnimeTint tile to Quick Settings.
     * Only available on Android 13 (API 33) and above. Returns true when the
     * request was dispatched, false otherwise.
     */
    private fun requestAddTile(): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) return false
        val manager = getSystemService(Context.STATUS_BAR_SERVICE) as? StatusBarManager
            ?: return false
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