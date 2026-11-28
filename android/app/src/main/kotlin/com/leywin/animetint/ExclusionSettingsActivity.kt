package com.leywin.animetint

import android.content.Intent
import android.content.pm.ApplicationInfo
import android.content.pm.PackageManager
import android.graphics.drawable.Drawable
import android.os.Bundle
import android.text.Editable
import android.text.TextWatcher
import android.util.Log
import android.view.View
import android.view.ViewGroup
import android.widget.ArrayAdapter
import android.widget.CheckBox
import android.widget.EditText
import android.widget.ImageView
import android.widget.ListView
import android.widget.TextView
import android.widget.Toast
import androidx.appcompat.app.AppCompatActivity

/**
 * Settings activity for managing app exclusions.
 *
 * Shows every launchable app with a checkbox; checked apps are excluded from the
 * screen filter overlay. The accessibility service must be enabled for the
 * overlay to know which app is in the foreground.
 */
class ExclusionSettingsActivity : AppCompatActivity() {

    companion object {
        private const val TAG = "ExclusionSettings"
        const val ACTION_MANAGE_EXCLUSIONS = "com.leywin.animetint.MANAGE_EXCLUSIONS"
    }

    private var adapter: AppExclusionAdapter? = null
    private var allApps: List<AppInfo> = emptyList()
    private var excludedPackages: MutableSet<String> = mutableSetOf()

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        setContentView(R.layout.activity_exclusion_settings)

        supportActionBar?.setDisplayHomeAsUpEnabled(true)
        supportActionBar?.title = getString(R.string.exclusion_settings_title)

        excludedPackages = ExcludedAppsService.loadExcludedPackages(this).toMutableSet()

        val listView = findViewById<ListView>(R.id.exclusion_list)
        adapter = AppExclusionAdapter(this, allApps)
        listView.adapter = adapter

        findViewById<View>(R.id.open_accessibility_button).setOnClickListener {
            ExcludedAppsService.openAccessibilitySettings(this)
        }

        findViewById<EditText>(R.id.app_search).addTextChangedListener(object : TextWatcher {
            override fun beforeTextChanged(s: CharSequence?, start: Int, count: Int, after: Int) = Unit
            override fun onTextChanged(s: CharSequence?, start: Int, before: Int, count: Int) {
                applyFilter(s?.toString().orEmpty())
            }

            override fun afterTextChanged(s: Editable?) = Unit
        })

        loadApps()
    }

    override fun onResume() {
        super.onResume()
        // Reflect whether the accessibility service is enabled.
        val enabled = ExcludedAppsService.checkServiceEnabled(this)
        findViewById<TextView>(R.id.service_status).apply {
            text = getString(
                if (enabled) R.string.exclusion_service_enabled else R.string.exclusion_service_disabled
            )
        }
    }

    override fun onSupportNavigateUp(): Boolean {
        finish()
        return true
    }

    private fun loadApps() {
        val pm = packageManager
        val intent = Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER)

        allApps = try {
            pm.queryIntentActivities(intent, 0)
                .mapNotNull { resolveInfo ->
                    val pkg = resolveInfo.activityInfo.packageName
                    val appInfo = try {
                        pm.getApplicationInfo(pkg, 0)
                    } catch (e: PackageManager.NameNotFoundException) {
                        null
                    }
                    AppInfo(
                        packageName = pkg,
                        label = resolveInfo.loadLabel(pm).toString(),
                        icon = resolveInfo.loadIcon(pm),
                        isSystem = appInfo != null &&
                            (appInfo.flags and ApplicationInfo.FLAG_SYSTEM) != 0,
                    )
                }
                // The app itself cannot usefully be excluded.
                .filter { it.packageName != packageName }
                .distinctBy { it.packageName }
                .sortedBy { it.label.lowercase() }
        } catch (e: Exception) {
            Log.w(TAG, "Failed to query installed apps", e)
            emptyList()
        }

        // Entries for apps uninstalled since they were excluded are dropped.
        val installed = allApps.mapTo(HashSet()) { it.packageName }
        val previousSize = excludedPackages.size
        excludedPackages.retainAll(installed)
        if (excludedPackages.size != previousSize) {
            ExcludedAppsService.saveExcludedPackages(this, excludedPackages)
        }

        adapter?.setItems(allApps)
        applyFilter(findViewById<EditText>(R.id.app_search).text?.toString().orEmpty())
    }

    private fun applyFilter(query: String) {
        val filtered = if (query.isBlank()) {
            allApps
        } else {
            allApps.filter { it.label.contains(query, ignoreCase = true) }
        }
        adapter?.setItems(filtered)
    }

    private fun onExclusionToggled(packageName: String, excluded: Boolean) {
        if (excluded) {
            excludedPackages.add(packageName)
        } else {
            excludedPackages.remove(packageName)
        }
        ExcludedAppsService.saveExcludedPackages(this, excludedPackages)
    }

    data class AppInfo(
        val packageName: String,
        val label: String,
        val icon: Drawable,
        val isSystem: Boolean,
    )

    private inner class AppExclusionAdapter(
        private val context: ExclusionSettingsActivity,
        items: List<AppInfo>,
    ) : ArrayAdapter<AppInfo>(context, 0, items.toMutableList()) {

        fun setItems(newItems: List<AppInfo>) {
            setNotifyOnChange(false)
            clear()
            addAll(newItems)
            notifyDataSetChanged()
        }

        override fun getView(position: Int, convertView: View?, parent: ViewGroup): View {
            val view = convertView
                ?: layoutInflater.inflate(R.layout.exclusion_list_item, parent, false)
            val item = getItem(position) ?: return view

            view.findViewById<TextView>(R.id.app_name).text = item.label
            view.findViewById<ImageView>(R.id.app_icon).setImageDrawable(item.icon)

            val checkBox = view.findViewById<CheckBox>(R.id.exclude_checkbox)
            checkBox.setOnCheckedChangeListener(null)
            checkBox.isChecked = excludedPackages.contains(item.packageName)
            checkBox.setOnCheckedChangeListener { _, isChecked ->
                onExclusionToggled(item.packageName, isChecked)
            }

            return view
        }
    }
}
