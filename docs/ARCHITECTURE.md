# AnimeTint architecture

## Settings storage

There is exactly one authoritative store for filter and overlay state:

| What | Where | Read by |
| --- | --- | --- |
| `tint_color`, `tint_intensity`, `noise_intensity`, `grain_scale`, `animate_grain`, `grain_blend`, `vignette_intensity` | `animetint_prefs` (native `SharedPreferences`) | Flutter via `com.leywin.animetint/settings`, tile service, tile preferences activity, `OverlaySync` |
| `overlay_enabled` (user intent; the live state is `OverlayService.isRunning`) | `animetint_prefs` | Flutter, tile service |
| `builtin_presets` (JSON snapshot written by Dart) | `animetint_prefs` | `BuiltInPresets`, tile preferences activity |
| `excluded_packages`, `current_foreground_package` | `animetint_exclusion_prefs` | `ExcludedAppsService`, `OverlayService` |
| `custom_presets`, `theme`, `first_launch_completed` | `FlutterSharedPreferences` (Flutter only) | Flutter |

`AnimeTintPrefs.kt` is the single Kotlin accessor for the canonical store. It
reads tolerantly (a value written by an older build as `Int`/`Float` is still
readable) and never throws on corrupt data.

`SettingsProvider` keeps the values in memory so widgets read them
synchronously. On startup `load()` hydrates from the native store and migrates
legacy `shared_preferences` values once, then deletes those legacy keys. Every
edit updates memory immediately, notifies listeners, persists to the native
store after a 120 ms debounce, and pushes the overlay payload after an 80 ms
debounce. `refreshFromStore()` re-reads the native store when the app resumes so
changes made by the tile are picked up.

The overlay isolate (`overlayMain`) never reads preferences. It starts with the
same defaults and receives the complete filter payload over
`x-slayer/overlay_messenger` whenever the overlay starts or a setting changes.

## Presets

`FilterPreset.builtIns` in Dart is the only definition of the built-in presets.
At startup the app writes them to `animetint_prefs.builtin_presets` as JSON;
Kotlin parses that snapshot (`BuiltInPresets`). There is no Kotlin preset table.

The active preset is derived by comparing the current filter state with the
preset values. Nothing stores a preset id, so a preset can never be "active"
while the visible filter differs from it.

## Overlay window

`OverlayService` creates one `FlutterView` attached to one cached
`FlutterEngine`. Repeated start requests reuse the existing view. Full-cover
windows are `MATCH_PARENT x MATCH_PARENT` anchored top-left of the real display
with `FLAG_LAYOUT_NO_LIMITS | FLAG_LAYOUT_IN_SCREEN`, no window alpha override,
and a translucent pixel format, so the Flutter viewport and the window always
describe the same rectangle in any orientation.

Hiding the overlay is a window-level operation (alpha 0 + `GONE`, engine
paused) performed by the native side:

- the accessibility service calls `OverlayService.refreshVisibility()` when the
  foreground package changes or the exclusion list is saved
- the overlay is restored as soon as an allowed app comes to the foreground
- the window is never resized to hide it, so no stale frame is left behind

Closing the overlay detaches the view, pauses the cached engine (its tickers and
timers stop) and leaves the engine ready for an instant restart.

## Overlay state synchronisation

The native side owns the real state (`OverlayService.isRunning`). Flutter learns
about it from the `com.leywin.animetint/events` event channel, which the main
activity forwards from `OverlayEvents`. `HomeScreen` subscribes while mounted and
re-checks on resume; there is no periodic polling. A stale in-flight status
reply is discarded by comparing request counters. Flutter-initiated
enable/disable waits for the native state to actually change before reporting
success, and only then updates the quick settings tile.

## Manual device checklist

Automated tests cannot create a real system overlay, so verify on a device:

- grant / revoke "Display over other apps", then toggle the overlay
- enable and disable from the app, from Quick Settings, and both in quick
  succession
- change every slider and check the effect matches the label live
- apply each built-in preset, then save, update, rename, delete and undo a
  custom preset
- switch into an excluded app, switch back to an allowed app
- rotate the device with the overlay on; check the status bar, navigation bar
  and cutout areas are covered with no diagonal or rectangular seams
- lock and unlock the screen, force-stop the app, restart the device
- keep the overlay running for a long session and check battery/CPU

## Device verification log

Performed on a Xiaomi A015, Android 17 (SDK 37), 1080x2400 at 420 dpi,
with the debug build and the overlay permission granted over adb.

Verified:

- full-cover window frame equals the display in portrait (`[0,0][1080,2400]`)
  and landscape (`[0,0][2400,1080]`), anchored top-left, including both system
  bars and the cutout area
- no diagonal seams, rectangular boundaries or leftover tint after disabling
- zero tint/grain when the layer is disabled, and when an excluded app is in
  front (native `refreshVisibility`, no polling)
- restore of the overlay when leaving the excluded app
- quick settings tile follows the real `isRunning` state, toggles the overlay,
  and stays consistent under a rapid double tap
- applying a preset from the tile's long-press activity persisted the exact
  canonical values and updated the live overlay
- settings survive process death; the legacy `shared_preferences` values were
  migrated into the native store
- a static overlay produces 0-3 frames per 5 s; an animated overlay previously
  produced ~120 frames per second because the grain used a vsync ticker. The
  grain now advances from a 24 fps timer, which was observed to activate
  (`Grain timer: animating=true`) but could not be visually re-verified because
  the device display powered off during the session.

Known device behaviour:

- `dumpsys window` reports `alpha=0.8` for the overlay window even though the
  app requests alpha 1.0 and the shipped APK contains no 0.8 constant,
  suggesting an OS policy for third-party overlay windows on this firmware.
  The visible tint is therefore slightly weaker than the slider value on such
  devices.
