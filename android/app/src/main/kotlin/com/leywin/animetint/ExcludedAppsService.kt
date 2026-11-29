package com.leywin.animetint

import android.accessibilityservice.AccessibilityService
import android.accessibilityservice.AccessibilityServiceInfo
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.SharedPreferences
import android.os.Build
import android.provider.Settings
import android.util.Log
import android.view.accessibility.AccessibilityEvent
import flutter.overlay.window.flutter_overlay_window.OverlayService
import java.util.concurrent.ConcurrentHashMap

/**
 * Accessibility service that tracks the currently foreground app package name.
 * Used by the overlay service to determine if the overlay should be shown for
 * the current app (app exclusion feature).
 *
 * Must be enabled by the user in Settings > Accessibility > AnimeTint App Exclusions.
 */
class ExcludedAppsService : AccessibilityService() {

    companion object {
        private const val TAG = "ExcludedAppsService"
        const val PREFS_NAME = "animetint_exclusion_prefs"
        const val KEY_EXCLUDED_PACKAGES = "excluded_packages"
        private const val KEY_SERVICE_ENABLED = "service_enabled"
        const val KEY_CURRENT_PACKAGE = "current_foreground_package"

        /** Current foreground package name, null if unknown. */
        @Volatile var currentPackage: String? = null

        /** Cached set of excluded package names. */
        @Volatile var excludedPackagesCache = ConcurrentHashMap<String, Boolean>()

        /** Whether the accessibility service is enabled by the user. */
        @Volatile var isServiceEnabled = false

        /** Loads excluded packages from SharedPreferences into cache. */
        fun loadExcludedPackages(context: Context): Set<String> {
            val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            val json = prefs.getString(KEY_EXCLUDED_PACKAGES, "[]")
            try {
                val array = org.json.JSONArray(json)
                excludedPackagesCache.clear()
                for (i in 0 until array.length()) {
                    excludedPackagesCache[array.getString(i)] = true
                }
            } catch (e: Exception) {
                Log.w(TAG, "Failed to parse excluded packages", e)
            }
            return excludedPackagesCache.keys.toSet()
        }

        /** Saves excluded packages to SharedPreferences. */
        fun saveExcludedPackages(context: Context, packages: Set<String>) {
            val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            val array = org.json.JSONArray(packages.toList())
            prefs.edit().putString(KEY_EXCLUDED_PACKAGES, array.toString()).apply()
            excludedPackagesCache.clear()
            for (pkg in packages) {
                excludedPackagesCache[pkg] = true
            }
            // Apply the new list to the live window immediately when the
            // current app's status changed because of this edit.
            OverlayService.refreshVisibility()
        }

        /** Checks if a package is excluded. */
        fun isExcluded(packageName: String?): Boolean {
            return packageName != null && excludedPackagesCache[packageName] == true
        }

        /** Checks if the overlay should be shown for the current foreground app. */
        fun shouldShowOverlay(): Boolean {
            val pkg = currentPackage
            if (pkg == null) return true // Unknown package, show overlay
            return !isExcluded(pkg)
        }

        /** Returns whether the accessibility service is currently enabled. */
        fun checkServiceEnabled(context: Context): Boolean {
            try {
                val enabledServices = Settings.Secure.getString(
                    context.contentResolver,
                    Settings.Secure.ENABLED_ACCESSIBILITY_SERVICES
                ) ?: ""
                val componentName = ComponentName(context, ExcludedAppsService::class.java).flattenToString()
                isServiceEnabled = enabledServices.contains(componentName)
                return isServiceEnabled
            } catch (e: Exception) {
                Log.w(TAG, "Failed to check service enabled state", e)
                return false
            }
        }

        /** Opens the accessibility settings screen for the user to enable the service. */
        fun openAccessibilitySettings(context: Context) {
            val intent = Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS)
            intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            context.startActivity(intent)
        }
    }

    override fun onCreate() {
        super.onCreate()
        Log.d(TAG, "ExcludedAppsService created")
        // Load excluded packages on service creation
        ExcludedAppsService.loadExcludedPackages(this)
    }

    override fun onAccessibilityEvent(event: AccessibilityEvent?) {
        event?.packageName?.toString()?.let { packageName ->
            // Update the current foreground package
            if (currentPackage != packageName) {
                currentPackage = packageName
                Log.d(TAG, "Foreground app changed: $packageName")
                // Save to SharedPreferences for overlay to read
                val prefs = getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
                prefs.edit().putString(KEY_CURRENT_PACKAGE, packageName).apply()
                // Hide or show the overlay now instead of waiting for the
                // Flutter isolate to poll. Runs on the accessibility service's
                // main thread, like every other WindowManager call.
                OverlayService.refreshVisibility()
            }
        }
    }

    override fun onInterrupt() {
        Log.d(TAG, "ExcludedAppsService interrupted")
    }

    override fun onServiceConnected() {
        super.onServiceConnected()
        Log.d(TAG, "ExcludedAppsService connected")
        isServiceEnabled = true
        currentPackage = null
        getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            .edit()
            .putBoolean(KEY_SERVICE_ENABLED, true)
            .apply()
        // The overlay may have been hidden by a previous session or the service
        // may have been re-enabled: reconcile the window with the live state.
        OverlayService.refreshVisibility()
        // Configure the service to receive window state changes
        val info = AccessibilityServiceInfo().apply {
            eventTypes = AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED or AccessibilityEvent.TYPE_WINDOW_CONTENT_CHANGED
            packageNames = null // Monitor all packages
            feedbackType = AccessibilityServiceInfo.FEEDBACK_GENERIC
            notificationTimeout = 100
        }
        setServiceInfo(info)
    }

    override fun onDestroy() {
        super.onDestroy()
        getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            .edit()
            .putBoolean(KEY_SERVICE_ENABLED, false)
            .apply()
        currentPackage = null
        Log.d(TAG, "ExcludedAppsService destroyed")
        isServiceEnabled = false
        currentPackage = null
    }
}