package com.leywin.animetint

import android.app.Activity
import android.app.AlertDialog
import android.content.Intent
import android.content.SharedPreferences
import android.os.Bundle
import android.util.Log
import android.widget.ArrayAdapter
import flutter.overlay.window.flutter_overlay_window.OverlayService
import io.flutter.plugin.common.MethodChannel

/**
 * Target of the tile's native long-press action
 * [android.service.quicksettings.TileService.ACTION_QS_TILE_PREFERENCES].
 *
 * Shows a dialog with built-in presets. Selecting one applies it immediately
 * and restarts the overlay with the new settings.
 */
class TilePreferencesActivity : Activity() {

    companion object {
        private const val CHANNEL = "com.leywin.animetint/tile"
        private const val TAG = "TilePreferences"
    }

    private var channel: MethodChannel? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)

        // Set up a MethodChannel to communicate with Flutter (for future custom presets)
        // For now we just use the built-in presets
        val flutterEngine = (application as io.flutter.embedding.engine.FlutterEngine)?.dartExecutor
        if (flutterEngine != null) {
            channel = MethodChannel(flutterEngine.binaryMessenger, CHANNEL)
        }

        showPresetPicker()
    }

    private fun showPresetPicker() {
        val presets = listOf(
            PresetOption("cinematic", "Cinematic", "Balanced warm tint with moderate grain and vignette"),
            PresetOption("noir", "Noir", "Dark high-contrast look with strong grain and heavy vignette"),
            PresetOption("vintage", "Vintage", "Sepia tone with visible grain and classic vignette"),
            PresetOption("warm", "Warm", "Subtle warm tint, light grain, minimal vignette"),
            PresetOption("cool", "Cool", "Subtle cool tint, light grain, minimal vignette")
        )

        val adapter = ArrayAdapter<PresetOption>(
            this,
            android.R.layout.select_dialog_singlechoice,
            presets
        )

        AlertDialog.Builder(this)
            .setTitle("Select Preset")
            .setAdapter(adapter) { _, which ->
                val selected = presets[which]
                applyPreset(selected.id)
            }
            .setNegativeButton("Cancel") { _, _ -> finish() }
            .setOnCancelListener { finish() }
            .create()
            .show()
    }

    private fun applyPreset(presetId: String) {
        // Call the MainActivity's applyPreset method via MethodChannel
        // Since MainActivity may not be running, we'll use SharedPreferences + restart overlay
        val wasRunning = OverlayService.isRunning
        if (wasRunning) {
            stopOverlay()
        }

        // Apply preset to SharedPreferences
        applyPresetToPrefs(presetId)

        // Restart overlay if it was running
        if (wasRunning) {
            android.os.Handler(android.os.Looper.getMainLooper()).postDelayed({ startOverlay() }, 500)
        }

        // Refresh the tile
        AnimeTintTileService.requestRefresh(this)

        finish()
    }

    private fun applyPresetToPrefs(presetId: String) {
        val presetMap = mapOf(
            "cinematic" to jsonObject(
                tintColor = 0xFFFFB74D,
                tintIntensity = 0.18,
                noiseIntensity = 0.12,
                grainScale = 1.2,
                animateGrain = true,
                grainBlend = 1,
                vignetteIntensity = 0.25
            ),
            "noir" to jsonObject(
                tintColor = 0xFF000000,
                tintIntensity = 0.25,
                noiseIntensity = 0.20,
                grainScale = 1.5,
                animateGrain = true,
                grainBlend = 0,
                vignetteIntensity = 0.40
            ),
            "vintage" to jsonObject(
                tintColor = 0xFFF0C48A,
                tintIntensity = 0.12,
                noiseIntensity = 0.15,
                grainScale = 1.0,
                animateGrain = true,
                grainBlend = 2,
                vignetteIntensity = 0.30
            ),
            "warm" to jsonObject(
                tintColor = 0xFFFF9933,
                tintIntensity = 0.10,
                noiseIntensity = 0.05,
                grainScale = 0.8,
                animateGrain = false,
                grainBlend = 0,
                vignetteIntensity = 0.15
            ),
            "cool" to jsonObject(
                tintColor = 0xFF64B5F6,
                tintIntensity = 0.10,
                noiseIntensity = 0.05,
                grainScale = 0.8,
                animateGrain = false,
                grainBlend = 3,
                vignetteIntensity = 0.10
            )
        )

        val presetJson = presetMap[presetId] ?: return

        val prefs = getSharedPreferences("animetint_prefs", MODE_PRIVATE)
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

    private fun jsonObject(
        tintColor: Long,
        tintIntensity: Double,
        noiseIntensity: Double,
        grainScale: Double,
        animateGrain: Boolean,
        grainBlend: Int,
        vignetteIntensity: Double
    ): org.json.JSONObject {
        return org.json.JSONObject().apply {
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
    private fun intValue(json: org.json.JSONObject, key: String): Int = json.getLong(key).toInt()

    @Suppress("UNUSED_PARAMETER")
    private fun floatValue(json: org.json.JSONObject, key: String): Float = json.getDouble(key).toFloat()

    @Suppress("UNUSED_PARAMETER")
    private fun boolValue(json: org.json.JSONObject, key: String): Boolean = json.getBoolean(key)

    private fun startOverlay() {
        val intent = Intent(this, OverlayService::class.java)
        intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        intent.addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP)
        try {
            if (android.os.Build.VERSION.SDK_INT >= android.os.Build.VERSION_CODES.O) {
                startForegroundService(intent)
            } else {
                startService(intent)
            }
        } catch (e: Exception) {
            Log.e(TAG, "Failed to start overlay service", e)
        }
    }

    private fun stopOverlay() {
        val intent = Intent(this, OverlayService::class.java)
        try {
            stopService(intent)
        } catch (e: Exception) {
            Log.e(TAG, "Failed to stop overlay service", e)
        }
    }

    private data class PresetOption(
        val id: String,
        val name: String,
        val description: String
    ) {
        override fun toString(): String = "$name — $description"
    }
}