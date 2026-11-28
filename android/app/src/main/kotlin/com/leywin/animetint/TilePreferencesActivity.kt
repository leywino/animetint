package com.leywin.animetint

import android.app.Activity
import android.app.AlertDialog
import android.content.Intent
import android.os.Bundle
import android.widget.ArrayAdapter

/**
 * Target of the tile's native long-press action
 * [android.service.quicksettings.TileService.ACTION_QS_TILE_PREFERENCES].
 *
 * Lists the canonical built-in presets (snapshot written by Flutter) and applies
 * the selected one to the shared preference store. The running overlay is
 * refreshed in place; it is never torn down and restarted.
 */
class TilePreferencesActivity : Activity() {

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        showPresetPicker()
    }

    private fun showPresetPicker() {
        val presets = BuiltInPresets.all(this)
        if (presets.isEmpty()) {
            AlertDialog.Builder(this)
                .setTitle(R.string.tile_presets_unavailable_title)
                .setMessage(R.string.tile_presets_unavailable_message)
                .setPositiveButton(R.string.tile_open_app) { _, _ ->
                    startActivity(
                        Intent(this, MainActivity::class.java)
                            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    )
                    finish()
                }
                .setNegativeButton(android.R.string.cancel) { _, _ -> finish() }
                .setOnCancelListener { finish() }
                .show()
            return
        }

        val adapter = ArrayAdapter<String>(
            this,
            android.R.layout.select_dialog_singlechoice,
            presets.map { it.name }
        )

        AlertDialog.Builder(this)
            .setTitle(R.string.tile_presets_title)
            .setAdapter(adapter) { _, which ->
                val preset = presets.getOrNull(which)
                if (preset != null) {
                    OverlaySync.applyFilterState(this, preset.toFilterValues())
                }
                finish()
            }
            .setNegativeButton(android.R.string.cancel) { _, _ -> finish() }
            .setOnCancelListener { finish() }
            .create()
            .show()
    }
}
