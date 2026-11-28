package com.leywin.animetint

import android.content.Context
import android.content.SharedPreferences
import android.util.Log

/**
 * Canonical filter and overlay settings, shared by the Flutter app and every
 * native component (Quick Settings tile, tile preferences, overlay service).
 *
 * The key names, types and defaults mirror `FilterState` in
 * `lib/controller/filter_state.dart`. Flutter reads and writes this file through
 * the `com.leywin.animetint/settings` channel instead of duplicating values in
 * `SharedPreferences`, so there is exactly one source of truth.
 */
object AnimeTintPrefs {
    private const val TAG = "AnimeTintPrefs"

    const val FILE_NAME = "animetint_prefs"

    const val KEY_TINT_COLOR = "tint_color"
    const val KEY_TINT_INTENSITY = "tint_intensity"
    const val KEY_NOISE_INTENSITY = "noise_intensity"
    const val KEY_GRAIN_SCALE = "grain_scale"
    const val KEY_ANIMATE_GRAIN = "animate_grain"
    const val KEY_GRAIN_BLEND = "grain_blend"
    const val KEY_VIGNETTE_INTENSITY = "vignette_intensity"
    const val KEY_OVERLAY_ENABLED = "overlay_enabled"

    /** JSON snapshot of the built-in presets, written by Flutter on startup. */
    const val KEY_BUILTIN_PRESETS = "builtin_presets"

    // Must match FilterState.defaults in Dart.
    const val DEFAULT_TINT_COLOR = 0xFFFFB74DL
    const val DEFAULT_TINT_INTENSITY = 0.15f
    const val DEFAULT_NOISE_INTENSITY = 0.08f
    const val DEFAULT_GRAIN_SCALE = 1.0f
    const val DEFAULT_ANIMATE_GRAIN = false
    const val DEFAULT_GRAIN_BLEND = 0
    const val DEFAULT_VIGNETTE_INTENSITY = 0.0f

    fun prefs(context: Context): SharedPreferences =
        context.getSharedPreferences(FILE_NAME, Context.MODE_PRIVATE)

    /**
     * Returns only the values that are actually stored, using the same wire keys
     * as [com.leywin.animetint.MainActivity]'s settings channel. An empty map
     * tells Flutter that it still has to migrate its legacy preferences.
     */
    fun readFilterState(context: Context): Map<String, Any> {
        val prefs = prefs(context)
        val values = LinkedHashMap<String, Any>()
        try {
            if (prefs.contains(KEY_TINT_COLOR)) {
                values["tintColor"] = readLong(prefs, KEY_TINT_COLOR, DEFAULT_TINT_COLOR)
            }
            if (prefs.contains(KEY_TINT_INTENSITY)) {
                values["tintIntensity"] = readFloat(prefs, KEY_TINT_INTENSITY, DEFAULT_TINT_INTENSITY).toDouble()
            }
            if (prefs.contains(KEY_NOISE_INTENSITY)) {
                values["noiseIntensity"] = readFloat(prefs, KEY_NOISE_INTENSITY, DEFAULT_NOISE_INTENSITY).toDouble()
            }
            if (prefs.contains(KEY_GRAIN_SCALE)) {
                values["grainScale"] = readFloat(prefs, KEY_GRAIN_SCALE, DEFAULT_GRAIN_SCALE).toDouble()
            }
            if (prefs.contains(KEY_ANIMATE_GRAIN)) {
                values["animateGrain"] = readBoolean(prefs, KEY_ANIMATE_GRAIN, DEFAULT_ANIMATE_GRAIN)
            }
            if (prefs.contains(KEY_GRAIN_BLEND)) {
                values["grainBlend"] = readInt(prefs, KEY_GRAIN_BLEND, DEFAULT_GRAIN_BLEND)
            }
            if (prefs.contains(KEY_VIGNETTE_INTENSITY)) {
                values["vignetteIntensity"] = readFloat(prefs, KEY_VIGNETTE_INTENSITY, DEFAULT_VIGNETTE_INTENSITY).toDouble()
            }
        } catch (e: Exception) {
            Log.e(TAG, "Unable to read stored filter state", e)
        }
        return values
    }

    /** Applies the keys present in [values]; unknown keys are ignored. */
    fun writeFilterState(context: Context, values: Map<*, *>?) {
        if (values == null) return
        val editor = prefs(context).edit()
        (values["tintColor"] as? Number)?.let {
            editor.putLong(KEY_TINT_COLOR, it.toLong() and 0xFFFFFFFFL)
        }
        (values["tintIntensity"] as? Number)?.let {
            editor.putFloat(KEY_TINT_INTENSITY, it.toFloat())
        }
        (values["noiseIntensity"] as? Number)?.let {
            editor.putFloat(KEY_NOISE_INTENSITY, it.toFloat())
        }
        (values["grainScale"] as? Number)?.let {
            editor.putFloat(KEY_GRAIN_SCALE, it.toFloat())
        }
        (values["animateGrain"] as? Boolean)?.let {
            editor.putBoolean(KEY_ANIMATE_GRAIN, it)
        }
        (values["grainBlend"] as? Number)?.let {
            editor.putInt(KEY_GRAIN_BLEND, it.toInt())
        }
        (values["vignetteIntensity"] as? Number)?.let {
            editor.putFloat(KEY_VIGNETTE_INTENSITY, it.toFloat())
        }
        editor.apply()
    }

    fun isOverlayEnabled(context: Context): Boolean =
        prefs(context).getBoolean(KEY_OVERLAY_ENABLED, false)

    fun setOverlayEnabled(context: Context, enabled: Boolean) {
        prefs(context).edit().putBoolean(KEY_OVERLAY_ENABLED, enabled).apply()
    }

    fun readBuiltInPresetSnapshot(context: Context): String? =
        prefs(context).getString(KEY_BUILTIN_PRESETS, null)

    fun writeBuiltInPresetSnapshot(context: Context, snapshot: String) {
        prefs(context).edit().putString(KEY_BUILTIN_PRESETS, snapshot).apply()
    }

    // Values written by older releases used different primitive types
    // (putInt for the color, putLong for intensities); tolerate both instead of
    // losing the stored settings with a ClassCastException.
    private fun readLong(prefs: SharedPreferences, key: String, fallback: Long): Long =
        try {
            prefs.getLong(key, fallback)
        } catch (e: ClassCastException) {
            try {
                prefs.getInt(key, fallback.toInt()).toLong()
            } catch (e2: ClassCastException) {
                fallback
            }
        }

    private fun readInt(prefs: SharedPreferences, key: String, fallback: Int): Int =
        try {
            prefs.getInt(key, fallback)
        } catch (e: ClassCastException) {
            try {
                prefs.getLong(key, fallback.toLong()).toInt()
            } catch (e2: ClassCastException) {
                fallback
            }
        }

    private fun readFloat(prefs: SharedPreferences, key: String, fallback: Float): Float =
        try {
            prefs.getFloat(key, fallback)
        } catch (e: ClassCastException) {
            try {
                prefs.getLong(key, fallback.toLong()).toFloat()
            } catch (e2: ClassCastException) {
                fallback
            }
        }

    private fun readBoolean(prefs: SharedPreferences, key: String, fallback: Boolean): Boolean =
        try {
            prefs.getBoolean(key, fallback)
        } catch (e: ClassCastException) {
            fallback
        }
}
