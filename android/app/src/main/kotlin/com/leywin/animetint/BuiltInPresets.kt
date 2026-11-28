package com.leywin.animetint

import android.content.Context
import android.util.Log
import org.json.JSONObject

/**
 * A built-in filter preset.
 *
 * These definitions are not declared in Kotlin: Flutter owns the canonical list
 * (`FilterPreset.builtIns`) and writes a JSON snapshot into
 * [AnimeTintPrefs.KEY_BUILTIN_PRESETS] at startup. Native components only read
 * that snapshot, so ids and parameters can never drift from what the app shows.
 */
data class BuiltInPreset(
    val id: String,
    val name: String,
    val tintColor: Long,
    val tintIntensity: Float,
    val noiseIntensity: Float,
    val grainScale: Float,
    val animateGrain: Boolean,
    val grainBlend: Int,
    val vignetteIntensity: Float,
) {
    /** Canonical wire keys, identical to [AnimeTintPrefs.writeFilterState]. */
    fun toFilterValues(): Map<String, Any> = mapOf(
        "tintColor" to tintColor,
        "tintIntensity" to tintIntensity,
        "noiseIntensity" to noiseIntensity,
        "grainScale" to grainScale,
        "animateGrain" to animateGrain,
        "grainBlend" to grainBlend,
        "vignetteIntensity" to vignetteIntensity,
    )
}

object BuiltInPresets {
    private const val TAG = "BuiltInPresets"

    /** Snapshot document written by Flutter. */
    fun all(context: Context): List<BuiltInPreset> {
        val raw = AnimeTintPrefs.readBuiltInPresetSnapshot(context) ?: return emptyList()
        return try {
            parse(raw)
        } catch (e: Exception) {
            Log.e(TAG, "Unable to parse the built-in preset snapshot", e)
            emptyList()
        }
    }

    fun byId(context: Context, id: String): BuiltInPreset? = all(context).firstOrNull { it.id == id }

    private fun parse(raw: String): List<BuiltInPreset> {
        val root = JSONObject(raw)
        val array = root.optJSONArray("presets") ?: return emptyList()
        val presets = ArrayList<BuiltInPreset>(array.length())
        val ids = HashSet<String>()
        for (index in 0 until array.length()) {
            val item = array.optJSONObject(index) ?: continue
            val id = item.optString("id").trim()
            val name = item.optString("name").trim()
            if (id.isEmpty() || name.isEmpty() || !ids.add(id)) continue
            presets.add(
                BuiltInPreset(
                    id = id,
                    name = name,
                    tintColor = item.optLong("tintColor", AnimeTintPrefs.DEFAULT_TINT_COLOR) and 0xFFFFFFFFL,
                    tintIntensity = item.optDouble("tintIntensity", AnimeTintPrefs.DEFAULT_TINT_INTENSITY.toDouble()).toFloat(),
                    noiseIntensity = item.optDouble("noiseIntensity", AnimeTintPrefs.DEFAULT_NOISE_INTENSITY.toDouble()).toFloat(),
                    grainScale = item.optDouble("grainScale", AnimeTintPrefs.DEFAULT_GRAIN_SCALE.toDouble()).toFloat(),
                    animateGrain = item.optBoolean("animateGrain", AnimeTintPrefs.DEFAULT_ANIMATE_GRAIN),
                    grainBlend = item.optInt("grainBlendMode", AnimeTintPrefs.DEFAULT_GRAIN_BLEND),
                    vignetteIntensity = item.optDouble("vignetteIntensity", AnimeTintPrefs.DEFAULT_VIGNETTE_INTENSITY.toDouble()).toFloat(),
                )
            )
        }
        return presets
    }
}
