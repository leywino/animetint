# AnimeTint Linux — architecture validation audit

Scope: is the Android app's architecture reproducible on **Fedora 43 + Hyprland
0.56.2 (Wayland)**, and what exactly can be reproduced? This document records
what was tested on real hardware, what the numbers were, and what is *not*
possible or *not* implemented.

Everything below was executed on this machine:

| | |
| --- | --- |
| OS | Fedora Linux 43 (Workstation) |
| Session | Wayland, `XDG_SESSION_TYPE=wayland`, `WAYLAND_DISPLAY=wayland-1` |
| Compositor | Hyprland 0.56.2 (`efb5099`), single output `HDMI-A-1` 2560×1440@144, scale 1 |
| Toolchain | rustc/cargo 1.x, smithay-client-toolkit 0.21.1, wayland-client 0.31.15 |
| Test tooling | `hyprctl`, `grim`, `wev`, `magick`, `swww`, `jq` |

The PoC lives in `linux/animetint-poc`; its test scripts in `linux/poc`.

---

## 1. Verdict

The protocol architecture is **sound**. A transparent, click-through,
always-on-top, multi-output, scale-correct overlay is achievable and was
measured working on Hyprland, including above fullscreen windows and with output
hotplug. The filter maths is reproducible *bit for bit* (grain tile) and to
within one 8-bit step (tint/vignette).

The one architectural conclusion that changes the plan: **software rasterisation
is the wrong production path**. It reaches the required 24 fps at 2560×1440, but
costs ~72 % of a CPU core. The production overlay must render on the GPU (EGL +
a single fragment shader); the maths and the tables used here port over
directly.

| Requirement | Result |
| --- | --- |
| Genuine layer-shell overlay, all edges anchored | **PASS** (`zwlr_layer_shell_v1` v5, `Layer::Overlay`, `0,0 2560×1440`) |
| Transparent background, per-pixel alpha | **PASS** (premultiplied ARGB8888 via `wl_shm`; no window alpha override) |
| Click-through, never blocks the mouse | **PASS**, measured with `wev` (§4) |
| Never takes keyboard focus | **PASS** (`KeyboardInteractivity::None`; `hyprctl activewindow` unchanged) |
| Above normal windows and above fullscreen | **PASS**, measured (§5) |
| Multi-monitor + hotplug + fractional scale | **PASS**, including a 2× scale headless output (§6) |
| Static overlay does not redraw | **PASS**: 1 frame per run, 40–70 ms CPU total over 8–10 s |
| 24 fps animated grain | **PASS in software at 72 % of one core** → GPU required for production (§7) |
| Exact app algorithms (seed 42, triangular, 0.35, 42 ms, vignette) | **PASS**, grain tile is byte-identical to the Dart VM (§8) |
| Per-app exclusions | **Possible** — `zwlr_foreign_toplevel_manager_v1` v3 is exposed; not implemented in the PoC (§9) |
| True blend against desktop content | **Not implemented, not recommended** (§3) |
| Tray / CLI / D-Bus / Flutter UI | **Not built yet** — this is the production phase (§11) |
| Suspend/resume, GNOME, KDE, X11, games | **Not tested** (§12) |

---

## 2. What the PoC is

`linux/animetint-poc` is a single Rust binary, deliberately standalone and
disposable:

* one `zwlr_layer_surface_v1` per `wl_output`, on the **overlay** layer, anchored
  to all four edges, exclusive zone `-1` (never moves other windows), size
  `0×0` so the compositor dictates the full extent;
* an **empty input region** (`wl_compositor.create_region` with nothing added)
  on every surface — this is what makes it click-through;
* `KeyboardInteractivity::None`;
* `set_buffer_scale(output scale)` with a buffer of `logical × scale` pixels, so
  it lands correctly on HiDPI and mixed-DPI setups;
* painting through `wl_shm` in premultiplied ARGB8888, one reused
  `wl_buffer` per surface, replaced only after the compositor releases it;
* output hotplug/removal handled live (create/destroy surfaces, never exit);
* the filter model, presets, grain tile, vignette and blend modes ported from
  the Dart sources, with the Dart VM's PRNG reproduced exactly.

Build and run:

```bash
cd linux && cargo build --release
./target/release/animetint-poc --help
./target/release/animetint-poc --preset builtin-vhs-retro --animate
./target/release/animetint-poc --probe                 # protocol inventory
./target/release/animetint-poc --list-outputs
```

---

## 3. Blend modes: what is actually true on Wayland

This is the point most likely to be misrepresented, so it is stated precisely.

**A Wayland client cannot read the desktop framebuffer.** There is no
`glReadPixels` of the screen. A translucent surface is composited by the
compositor with ordinary **source-over**; the client only ever supplies
premultiplied RGBA.

Therefore:

* The overlay implements `soft light`, `overlay`, `multiply` and `screen`
  **between the grain and the tint/vignette layers inside its own surface**.
  This is exactly what the Android app does: Skia blends the grain against the
  tint inside a translucent window, and SurfaceFlinger then composites that
  window over the display with source-over. So **parity with the app is real**,
  not an approximation of it.
* Blending the grain against the *desktop pixels themselves* is **not
  implemented and is impossible** without capturing the screen. If a future
  version did capture it, the visual result would differ from Android, because
  Android itself does not do that.

Measured proof of parity: with a flat `#808080` backdrop, tint `0xFFFFB74D`
@ 0.15, vignette 0.2, the composited screenshot is `146,135,120` at the centre
(predicted `146.2, 135.4, 119.5`) and `123,114,101` at the corner
(predicted `123.5, 114.5, 101.1`).

### Experimental backdrop compositing (not built)

Hyprland exposes both `zwlr_screencopy_manager_v1` (v3) and
`ext_image_copy_capture_manager_v1` (v1), so a capture-and-reblend overlay is
*technically* buildable. Reasons it is deliberately **not** part of the plan:

1. Feedback loop: capturing the output would include the overlay's own layer
   surfaces. Avoiding that requires hiding the surface during capture (visible
   flicker at 24 fps) — there is no "capture everything except my layer" API.
2. Latency: the blend would be one to two frames behind the desktop, which is
   worse than no blend at all for opaque content.
3. Cost: capturing and re-uploading 2560×1440 every frame at 24 fps dwarfs the
   rendering cost.

Status: **unavailable / not recommended**. If it is ever attempted it must be an
opt-in experiment with a visible warning, not the default path.

### Colour-LUT alternative for tint-only mode (not built)

`zwlr_gamma_control_manager_v1` (v1) is exposed. A warm tint could be applied as
a compositor gamma ramp with **no overlay surface at all** — cheaper, and it
still works over fullscreen games that bypass compositing. It cannot do grain or
vignette, it is global, and it affects capture/screenshots. Worth considering as
a "tint only, maximum compatibility" mode later. Not implemented.

---

## 4. Click-through and focus — measured

`wev` prints every input event its surface receives. The PoC covered the whole
output; the pointer was moved over the `wev` window with
`hyprctl dispatch 'hl.dsp.cursor.move({ x = …, y = … })'`.

```
active_window_with_overlay=wev
with_overlay_pointer_events_before=5 after=7
CLICK_THROUGH=PASS (pointer events reached wev under the overlay)
```

With the empty input region the pointer events reach the client underneath; the
overlay never becomes the active window. The mechanism is the same in the
fullscreen case (`before=1 after=5`).

Reproduce: `./poc/click_through_test.sh`.

---

## 5. Fullscreen — measured

`wev` fullscreened to `0,0 2560×1440`, overlay enabled with tint 0.3:

```
Layer level 3 (overlay):
    Layer …: xywh: 0 0 2560 1440, a: 1, namespace: animetint-poc
fullscreen_base_center=170,170,170
fullscreen_with_center=196,174,142      (predicted 195.5,173.9,142.1)
fullscreen_pointer_events_before=1 after=5
```

So on Hyprland 0.56.2 the overlay layer renders **above** a fullscreen window and
input still passes through. Two caveats that this host cannot test:

* games using direct scanout / tearing protocols can bypass compositing, in which
  case a layer surface may not be drawn at all;
* other compositors may hide top/overlay layers in fullscreen by policy.

Reproduce: `./poc/fullscreen_test.sh`.

---

## 6. Multi-monitor, hotplug and scale — measured

A second output was created live with `hyprctl output create headless`
(`HEADLESS-1`, 960×540 logical at **scale 2**):

```
OUTPUT name=HEADLESS-1 scale=2 layer=Overlay
CONFIGURE name=HEADLESS-1 size=960x540 scale=2
Monitor HDMI-A-1:  animetint-poc  xywh: 0 0 2560 1440
Monitor HEADLESS-1: animetint-poc xywh: 2560 0 960 540
```

The surface was created without restarting, at the output's own scale (so the
buffer is 1920×1080 for a 960×540 logical surface), and `hyprctl output remove
HEADLESS-1` produced `LAYER-CLOSED` with the remaining output untouched and the
process still running.

Resolution/scale changes arrive as `wl_output` updates plus new configures and
are handled by re-allocating the buffer and repainting.

---

## 7. Resource consumption — measured

2560×1440 (3.69 Mpx) per frame, release build, software rasteriser.

| Scenario | Duration | Frames | FPS | Render/frame | Process CPU | Peak RSS |
| --- | --- | --- | --- | --- | --- | --- |
| Static overlay | 10 s | **1** | — | 79 ms (once) | 70 ms total (0.7 %) | 17.4 MB |
| Static overlay | 8 s | **1** | — | 52 ms (once) | 40 ms total (0.5 %) | 17.9 MB |
| Animated, no vignette | 8 s | 190 | **23.6** | 30.7 ms | 5.82 s (**72 %** of a core) | 17.8 MB |
| Animated, vignette 0.3 | 8 s | 189 | 23.5 | 31.4 ms | 5.92 s (**74 %**) | 21.4 MB |
| Animated, VHS Retro preset | 8 s | 189 | 23.5 | 31.7 ms | 5.92 s (**74 %**) | 21.3 MB |

Interpretation:

* **Idle is genuinely free**: a static filter draws exactly one frame and then
  the process sleeps in `poll()` — no vsync ticker, no timer, no polling loop,
  matching the app's "static overlay = 0 frames" design.
* **24 fps is reachable but expensive in software.** 30 ms/frame is ~72 % of one
  core; a 4K display would roughly double it and miss the target.
* The table-driven rewrite of the compositing maths took the same workload from
  45.9 ms to 30.7 ms per frame (11.5 → 23.6 fps) by exploiting the fact that the
  grain composite is linear in the source alpha. That is the ceiling of cheap
  scalar optimisation; the next step is the GPU.
* **Production decision: EGL/GL.** One fragment shader computing tint →
  vignette → grain → blend from a 256×256 tile texture is a few hundred
  microseconds per frame at any resolution, and it removes the per-frame 14 MB
  CPU write. The CPU LUT approach in this PoC ports to the shader unchanged
  (same inputs, same formulas, same constants).

Reproduce:

```bash
./target/release/animetint-poc --seconds 8 --stats --quiet --animate --noise 0.12 --vignette 0
./target/release/animetint-poc --seconds 8 --stats --quiet --animate --noise 0.12 --vignette 0.3
./target/release/animetint-poc --seconds 8 --stats --quiet --noise 0.12 --vignette 0.3
```

`--stats` prints `RESULT frames=… avg_render_ms=… rss_kb=… cpu_ms=… wall_s=…`.

---

## 8. Algorithm parity — verified, not assumed

* **Grain tile is byte-identical to Dart.** `Random(42)` on the Dart VM is
  Multiply-with-Carry, base 2^32, `A = 0xffffda61`, with a Thomas-Wang 64-bit
  seed mix **and four warm-up cranks in the factory**. The Rust port reproduces
  the stream exactly; the test asserts the first 8 alphas, the alpha sum
  (`5_537_353`) and the white-pixel count (`33_003`) against values generated by
  `reference/grain_reference.dart` on the real Dart VM.
  *This caught a real bug*: without the four cranks the tile was off by one
  sample, which no visual check would have found.
* **Vignette geometry**: normalised `[-1,1]` space, radius `1.45`,
  `clear = clamp(0.62 − 0.32·I, 0, 1)`, alpha ramp to `I` at the rim. Unit
  tested and confirmed on screen (§3).
* **Grain alpha**: `clamp(noise,0,1) × 0.35`, per-pixel source alpha from the
  tile, blurred nowhere, `FilterQuality.none` → nearest sampling.
* **Animation**: 42 ms cadence at **absolute** deadlines (the PoC originally
  re-armed "42 ms after the callback", which silently stretched the period to
  render-time + 42 ms and produced 14 fps; fixed and verified at 23.6 fps).
  Whole-pixel jitter only.
* **Seven-value model**: identical keys, defaults and ranges, including the
  `0.0005` approximate-equality rule and the two `0.001` visibility thresholds.

Tests: `cd linux && cargo test --release` → **18 passed**.

---

## 9. Per-application exclusions

`--probe` shows Hyprland exposes:

```
zwlr_foreign_toplevel_manager_v1 v3
ext_foreign_toplevel_list_v1     v1
```

So the protocol needed to know which application is focused **does exist** here:
`zwlr_foreign_toplevel_manager_v1` reports every toplevel with `app_id`, `title`
and an `activated` state, which maps to the Android `currentPackage` role.

Design constraint carried over from Android: hiding must be a **window-level
operation**, never a resize — set the surface fully transparent (attach a fully
transparent buffer, or attach nothing) and stop rendering, exactly like the
app's `alpha 0 + GONE + paused engine`. Do not tear the surface down and do not
resize it.

Fallback when the protocol is missing (or gives no `app_id`): the exclusion
feature must be **explicitly disabled in the UI** with an explanation, never
silently pretending to work. This is the same "unsupported state" rule the
Android build uses for a missing accessibility service.

Not implemented in the PoC — this is production work.

---

## 10. Session integration: startup, hotkey, tray

* **Startup**: either `exec-once = /usr/bin/animetint-daemon` in
  `~/.config/hypr/hyprland.conf`, or (preferred) a `systemd --user` unit enabled
  with `systemctl --user enable --now animetint.service`, which also gives
  suspend/resume hooks and restart-on-failure. Both must be offered by the
  installer.
* **Global hotkey**: two supported paths —
  1. a Hyprland keybinding calling the CLI (`bind = SUPER SHIFT, T, exec,
     animetint toggle`) — simplest and works today;
  2. `hyprland_global_shortcuts_manager_v1` (present on this host), or
     `org.freedesktop.portal.GlobalShortcuts` on compositors without it.
* **Tray**: StatusNotifierItem (waybar is present here and supports it). Tray,
  CLI and the Flutter UI must all be **clients of the same daemon over D-Bus**;
  the daemon is the only writer of the config file. This is the direct analogue
  of the Android rule that `animetint_prefs` has exactly one writer path.
* **Hyprland 0.56 CLI note**: `hyprctl dispatch` is now a Lua expression
  (`hyprctl dispatch 'hl.dsp.focus({ workspace = "3" })'`,
  `hyprctl dispatch 'hl.dsp.cursor.move({ x = 10, y = 20 })'`). The old
  string form silently fails. Any scripts or docs must use the new form.

---

## 11. What still has to be built (production phase)

1. **Daemon** (`animetint-daemon`): owns the seven-value filter state, config
   persistence (atomic write), overlay lifecycle, presets, D-Bus API
   (`org.animetint.Filter`: `Enable/Disable/Toggle/SetFilter/ApplyPreset`,
   property `Active`, `PropertiesChanged`).
2. **GPU overlay**: EGL context on the layer surface, one fragment shader for
   tint → vignette → grain → blend, 256×256 tile texture uploaded once, damage
   only when something changes, 24 fps timer only while animating.
3. **Flutter UI reuse**: keep `FilterState`, `FilterLimits`, `FilterPreset`,
   `BlendMode`, `SettingsProvider` logic as the shared model. Replace
   `OverlayGateway` with a D-Bus client, keep the widgets. No Android code may
   regress: the Linux work stays behind platform abstractions.
4. **Tray + CLI + installer/uninstaller** (systemd user unit, Hyprland
   `exec-once` snippet, desktop file).
5. **Exclusions** via `zwlr_foreign_toplevel_manager_v1` with the disabled-state
   fallback.
6. **Tests**: keep the 18 unit tests, add D-Bus contract tests and the three
   on-compositor scripts (pixel parity, click-through, fullscreen) as a CI-able
   gate where a nested Hyprland is available.

---

## 12. Compatibility matrix and untested ground

| Environment | Expected | Evidence |
| --- | --- | --- |
| Fedora 43 + Hyprland 0.56.2, Wayland, 2560×1440@144 | Full overlay support | **Tested here**; all §4–§7 checks pass |
| Hyprland with multiple real outputs | Supported | Multi-output verified via headless output at 2× scale |
| sway / other wlroots compositors | Expected to work | layer-shell + foreign-toplevel are wlroots protocols; **untested** |
| KDE Plasma 6 (Wayland) | Likely overlay support (layer-shell), hotkey/tray differ | **untested** |
| GNOME (Wayland) | **No layer-shell** → no full-screen overlay without a Shell extension | **unsupported as-is**; must be detected and reported in the UI |
| X11 sessions | Different path (override-redirect ARGB window + XShape input region) | **not implemented** |
| Games with direct scanout | Overlay may not render | **untested** (no game on this host) |
| Suspend / resume | Must re-verify surfaces | **untested** (cannot suspend this host) |
| Fractional scaling (1.5×) | Buffer scale is integer-only; 1.5 needs `wp_fractional_scale_v1` | **not implemented** |
| HDR | Out of scope; `wp_color_management` not used | not supported |

---

## 13. Risks carried into the port

1. **GPU path is mandatory** — the measured 72 % CPU is not shippable for a
   filter people leave enabled all day.
2. **Blend-mode expectations** must be explained in the UI: the modes composite
   inside the overlay, exactly like Android, and do not interact with desktop
   pixels.
3. **GNOME is a different product** (extension, not client); decide whether to
   support it before promising a cross-desktop app.
4. **Fullscreen/exclusive games** may escape the overlay; gamma-LUT mode is the
   only mitigation and does not cover grain.
5. **Scale changes and hotplug** are already handled by events, but 1.5×
   fractional scaling needs `wp_fractional_scale_v1` before it looks right.
6. **Hyprland API churn** (0.56 changed the whole `hyprctl dispatch` surface)
   means integration scripts must target documented Lua dispatchers and be
   re-tested per release.
