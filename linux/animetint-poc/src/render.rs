//! Software rasteriser reproducing the three AnimeTint layers in premultiplied
//! alpha, exactly as the Flutter/Skia painters do on Android:
//!
//! 1. tint   — solid colour at `tintIntensity`, drawn onto a transparent surface
//! 2. vignette — black elliptical gradient, drawn source-over the tint
//! 3. grain  — the seed-42 tile, tiled, scaled, jittered, composited with the
//!             selected blend mode, at `noiseIntensity * 0.35` alpha
//!
//! The surface stays translucent; the compositor then composites the result
//! over the desktop with ordinary source-over. That is the same pipeline the
//! Android build has (Skia composites inside a translucent window,
//! SurfaceFlinger composites the window over the display), so these blend modes
//! are not an approximation of the app's behaviour — they are the app's
//! behaviour.
//!
//! ## Why the tables
//!
//! Compositing the grain with Skia semantics is
//!
//! ```text
//! out   = Sa*(1-A)*Cs + Sa*A*B(Cd,Cs) + (1-Sa)*A*Cd
//! alpha = Sa + A*(1-Sa)
//! ```
//!
//! which is *linear in Sa*, so it rewrites as `out = Sa*K + A*Cd` with
//! `K = (1-A)*Cs + A*(B(Cd,Cs) - Cd)`. Everything except `Sa` is a function of
//! the per-pixel vignette value only, so the vignette, the tint colour, the
//! blend mode and the tint opacity are baked into 256 lookup tables once per
//! change. The per-pixel loop is then a couple of loads and multiplies, which is
//! what gets a 2560×1440 software overlay to 24 fps on one core.

use crate::dart_random::DartRandom;
use crate::filter::FilterState;

pub const TILE_SIZE: usize = 256;
pub const TILE_PIXELS: usize = TILE_SIZE * TILE_SIZE;

/// Share of the slider value the noise texture contributes as alpha.
pub const GRAIN_CONTRAST: f32 = 0.35;

/// Relative radius at which the vignette reaches full strength.
pub const VIGNETTE_RADIUS: f32 = 1.45;

const BUCKETS: usize = 256;

/// Fraction of [`VIGNETTE_RADIUS`] that stays completely clear.
pub fn vignette_clear_fraction(intensity: f32) -> f32 {
    (0.62 - 0.32 * intensity.clamp(0.0, 1.0)).clamp(0.0, 1.0)
}

/// The 256×256 noise tile, identical to `_loadTile` in `film_grain_painter.dart`.
pub struct GrainTile {
    /// Per-pixel alpha, `abs(n) * 255` truncated.
    pub alpha: Vec<u8>,
    /// Per-pixel luminance: 255 for positive n, 0 otherwise.
    pub lum: Vec<u8>,
}

impl GrainTile {
    pub fn generate() -> Self {
        let mut rng = DartRandom::new(42);
        let mut alpha = vec![0u8; TILE_PIXELS];
        let mut lum = vec![0u8; TILE_PIXELS];
        for i in 0..TILE_PIXELS {
            // Triangular distribution: organic grain, not TV static.
            let n = rng.next_double() + rng.next_double() - 1.0;
            lum[i] = if n > 0.0 { 255 } else { 0 };
            // Dart: (n.abs() * 255).clamp(0, 255).toInt() — truncation, not rounding.
            alpha[i] = (n.abs() * 255.0).clamp(0.0, 255.0) as u8;
        }
        Self { alpha, lum }
    }
}

#[derive(Clone, Copy, PartialEq, Eq)]
struct CacheKey {
    width: usize,
    height: usize,
    tint_color: u32,
    blend: u8,
    tint_intensity: u32,
    vignette_intensity: u32,
    noise_intensity: u32,
}

/// Reusable, table-driven renderer for one surface size at a time.
pub struct Renderer {
    tile: GrainTile,
    key: Option<CacheKey>,

    /// Vignette alpha per pixel, quantised to 8 bits (empty when disabled).
    vignette: Vec<u8>,
    vignette_on: bool,

    /// Per-vignette-bucket compositing constants.
    alpha: [f32; BUCKETS],
    base: [[f32; 3]; BUCKETS],
    /// `K` for grain luminance 0 (black) and 1 (white).
    k: [[[f32; 3]; 2]; BUCKETS],

    /// Grain source alpha per tile pixel: `alpha/255 * 0.35 * noise`.
    grain_alpha: Vec<f32>,
    grain_on: bool,
}

impl Renderer {
    pub fn new(tile: GrainTile) -> Self {
        Self {
            tile,
            key: None,
            vignette: Vec::new(),
            vignette_on: false,
            alpha: [0.0; BUCKETS],
            base: [[0.0; 3]; BUCKETS],
            k: [[[0.0; 3]; 2]; BUCKETS],
            grain_alpha: vec![0.0; TILE_PIXELS],
            grain_on: false,
        }
    }

    fn configure(&mut self, width: usize, height: usize, st: &FilterState) {
        let key = CacheKey {
            width,
            height,
            tint_color: st.tint_color,
            blend: st.grain_blend,
            tint_intensity: st.tint_intensity.to_bits(),
            vignette_intensity: st.vignette_intensity.to_bits(),
            noise_intensity: st.noise_intensity.to_bits(),
        };
        if self.key == Some(key) {
            return;
        }
        self.key = Some(key);

        let tint_on = st.has_visible_tint();
        let ad = if tint_on { st.tint_intensity.clamp(0.0, 1.0) } else { 0.0 };
        let cd = st.tint_rgb();
        let blend = st.blend();
        let vig = st.vignette_intensity.clamp(0.0, 1.0);
        self.vignette_on = st.has_visible_vignette();
        self.grain_on = st.has_visible_grain();

        // Vignette alpha per pixel, baked once per intensity/size change.
        if self.vignette_on {
            self.vignette.resize(width * height, 0);
            let clear = vignette_clear_fraction(vig);
            let inv_span = if clear < 1.0 { 1.0 / (1.0 - clear) } else { 0.0 };
            let inv_w = 2.0 / width as f32;
            let inv_h = 2.0 / height as f32;
            for y in 0..height {
                let ny = (y as f32 + 0.5) * inv_h - 1.0;
                for x in 0..width {
                    let nx = (x as f32 + 0.5) * inv_w - 1.0;
                    let t = (nx * nx + ny * ny).sqrt() / VIGNETTE_RADIUS;
                    let v = if t <= clear {
                        0.0
                    } else {
                        ((t - clear) * inv_span).min(1.0) * vig
                    };
                    self.vignette[y * width + x] = (v * 255.0 + 0.5).clamp(0.0, 255.0) as u8;
                }
            }
        } else {
            self.vignette.clear();
        }

        // Per-bucket compositing constants.
        for bucket in 0..BUCKETS {
            let v = bucket as f32 / 255.0;
            let alpha = v + ad * (1.0 - v);
            let k_unpremult = if alpha > 0.0 { ad * (1.0 - v) / alpha } else { 0.0 };
            let base = [cd[0] * k_unpremult, cd[1] * k_unpremult, cd[2] * k_unpremult];
            self.alpha[bucket] = alpha;
            self.base[bucket] = base;
            for (index, cs) in [0.0f32, 1.0].into_iter().enumerate() {
                for c in 0..3 {
                    let blended = blend.channel(base[c], cs);
                    self.k[bucket][index][c] = (1.0 - alpha) * cs + alpha * (blended - base[c]);
                }
            }
        }

        // Grain source alpha per tile pixel.
        let scale = GRAIN_CONTRAST * st.noise_intensity.clamp(0.0, 1.0);
        for i in 0..TILE_PIXELS {
            self.grain_alpha[i] = self.tile.alpha[i] as f32 / 255.0 * scale;
        }
    }

    /// Renders into `dst` (ARGB8888, premultiplied, little-endian byte order).
    /// `pw`/`ph` are buffer pixels; `buffer_scale` maps them to surface-local
    /// coordinates for grain sampling.
    pub fn render(
        &mut self,
        dst: &mut [u8],
        pw: usize,
        ph: usize,
        buffer_scale: u32,
        st: &FilterState,
        jitter: (u32, u32),
    ) {
        if pw == 0 || ph == 0 {
            return;
        }
        let len = pw * ph * 4;
        if dst.len() < len {
            return;
        }
        let dst = &mut dst[..len];

        if !st.has_visible_tint() && !st.has_visible_grain() && !st.has_visible_vignette() {
            dst.fill(0);
            return;
        }

        self.configure(pw, ph, st);

        let inv_grain_scale = 1.0 / st.grain_scale.max(0.0001);
        let inv_buffer_scale = 1.0 / (buffer_scale.max(1) as f32);
        let (jx, jy) = (jitter.0 as f32, jitter.1 as f32);
        let vignette_on = self.vignette_on;
        let grain_on = self.grain_on;

        // Whole-pixel grain sample columns, shared by every row.
        let mut xs = vec![0usize; pw];
        for (x, slot) in xs.iter_mut().enumerate() {
            let local = (x as f32 + 0.5) * inv_buffer_scale;
            let tex = (local - jx) * inv_grain_scale;
            *slot = (tex.floor() as i64).rem_euclid(TILE_SIZE as i64) as usize;
        }

        for y in 0..ph {
            let row = &mut dst[y * pw * 4..(y + 1) * pw * 4];
            let vig_row = if vignette_on { &self.vignette[y * pw..(y + 1) * pw] } else { &[][..] };

            let local_y = (y as f32 + 0.5) * inv_buffer_scale;
            let tex_y = (local_y - jy) * inv_grain_scale;
            let y_index = (tex_y.floor() as i64).rem_euclid(TILE_SIZE as i64) as usize;
            let row_base = y_index * TILE_SIZE;

            for (x, chunk) in row.chunks_exact_mut(4).enumerate() {
                let bucket = if vignette_on { vig_row[x] as usize } else { 0 };
                let alpha = self.alpha[bucket];
                let base = &self.base[bucket];

                if !grain_on {
                    chunk.copy_from_slice(&pack(
                        base[0] * alpha,
                        base[1] * alpha,
                        base[2] * alpha,
                        alpha,
                    ));
                    continue;
                }

                let sample = row_base + xs[x];
                let sa = self.grain_alpha[sample];
                let white = (self.tile.lum[sample] >> 7) as usize;
                let k = &self.k[bucket][white];

                let out_alpha = alpha + sa * (1.0 - alpha);
                chunk.copy_from_slice(&pack(
                    sa * k[0] + base[0] * alpha,
                    sa * k[1] + base[1] * alpha,
                    sa * k[2] + base[2] * alpha,
                    out_alpha,
                ));
            }
        }
    }
}

#[inline(always)]
fn to_u8(v: f32) -> u8 {
    (v * 255.0 + 0.5).clamp(0.0, 255.0) as u8
}

#[inline(always)]
fn pack(r: f32, g: f32, b: f32, a: f32) -> [u8; 4] {
    let v = ((to_u8(a) as u32) << 24)
        | ((to_u8(r) as u32) << 16)
        | ((to_u8(g) as u32) << 8)
        | (to_u8(b) as u32);
    v.to_le_bytes()
}

/// Convenience wrapper used by the unit tests (the binary owns a [`Renderer`]).
#[cfg(test)]
pub fn render(
    dst: &mut [u8],
    pw: usize,
    ph: usize,
    buffer_scale: u32,
    st: &FilterState,
    tile: &GrainTile,
    jitter: (u32, u32),
) {
    let mut renderer = Renderer::new(GrainTile { alpha: tile.alpha.clone(), lum: tile.lum.clone() });
    renderer.render(dst, pw, ph, buffer_scale, st, jitter);
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::filter::FilterState;

    /// Values printed by `reference/grain_reference.dart` (real Dart VM).
    const DART_ALPHA8: [u8; 8] = [62, 29, 12, 106, 56, 43, 2, 112];
    const DART_LUM8: [u8; 8] = [0, 0, 0, 0, 0, 255, 255, 255];
    const DART_ALPHA_SUM: u32 = 5_537_353;
    const DART_WHITE_COUNT: usize = 33_003;

    #[test]
    fn grain_tile_is_bit_identical_to_dart() {
        let tile = GrainTile::generate();
        assert_eq!(&tile.alpha[..8], &DART_ALPHA8, "alpha prefix diverged from Dart");
        assert_eq!(&tile.lum[..8], &DART_LUM8, "luminance prefix diverged from Dart");
        assert_eq!(
            tile.alpha.iter().map(|a| *a as u32).sum::<u32>(),
            DART_ALPHA_SUM,
            "alpha sum diverged from Dart"
        );
        assert_eq!(tile.lum.iter().filter(|l| **l == 255).count(), DART_WHITE_COUNT);
    }

    #[test]
    fn vignette_geometry_matches_the_app() {
        assert!((vignette_clear_fraction(0.0) - 0.62).abs() < 1e-6);
        assert!((vignette_clear_fraction(1.0) - 0.30).abs() < 1e-6);
        assert!(vignette_clear_fraction(0.2) > vignette_clear_fraction(0.8));
        assert!((vignette_clear_fraction(-3.0) - 0.62).abs() < 1e-6);
        assert!((vignette_clear_fraction(9.0) - 0.30).abs() < 1e-6);
        assert!(VIGNETTE_RADIUS > 1.4142);
    }

    fn render_test(state: &FilterState, pw: usize, ph: usize) -> Vec<u8> {
        let tile = GrainTile::generate();
        let mut buf = vec![0u8; pw * ph * 4];
        render(&mut buf, pw, ph, 1, state, &tile, (0, 0));
        buf
    }

    #[test]
    fn tint_only_state_paints_a_translucent_tint() {
        let s = FilterState { noise_intensity: 0.0, vignette_intensity: 0.0, ..FilterState::default() };
        let buf = render_test(&s, 4, 4);
        let px = &buf[..4];
        let a = px[3];
        assert!((a as i32 - (0.15_f32 * 255.0).round() as i32).abs() <= 1, "alpha was {a}");
        assert!(px[2] > px[1] && px[1] > px[0], "expected warm orange, got {px:?}");
        for c in 0..3 {
            assert!(px[c] <= px[3], "channel {c} exceeds alpha: {px:?}");
        }
    }

    #[test]
    fn zero_everything_is_fully_transparent() {
        let s = FilterState {
            tint_intensity: 0.0,
            noise_intensity: 0.0,
            vignette_intensity: 0.0,
            ..FilterState::default()
        };
        assert!(render_test(&s, 8, 8).iter().all(|b| *b == 0));
    }

    #[test]
    fn vignette_darkens_edges_not_the_centre() {
        let s = FilterState {
            tint_intensity: 0.0,
            noise_intensity: 0.0,
            vignette_intensity: 1.0,
            ..FilterState::default()
        };
        let (w, h) = (64, 64);
        let buf = render_test(&s, w, h);
        let alpha_at = |x: usize, y: usize| buf[(y * w + x) * 4 + 3];
        let centre = alpha_at(w / 2, h / 2);
        let corner = alpha_at(0, 0);
        let edge = alpha_at(w / 2, 0);
        assert_eq!(centre, 0, "centre must stay clear");
        assert!(corner > 200, "corner should be near opaque black, got {corner}");
        assert!(corner >= edge, "corners must be at least as dark as edges");
    }

    #[test]
    fn grain_alpha_is_capped_by_contrast() {
        let s = FilterState {
            tint_intensity: 0.0,
            noise_intensity: 1.0,
            grain_scale: 1.0,
            grain_blend: 0,
            ..FilterState::default()
        };
        let tile = GrainTile::generate();
        let mut buf = vec![0u8; 256 * 256 * 4];
        render(&mut buf, 256, 256, 1, &s, &tile, (0, 0));
        let mut max_alpha = 0u8;
        for i in 0..256 * 256 {
            max_alpha = max_alpha.max(buf[i * 4 + 3]);
        }
        let expected = (GRAIN_CONTRAST * 255.0).round() as i32;
        assert!(
            (max_alpha as i32 - expected).abs() <= 2,
            "max grain alpha was {max_alpha}, expected ~{expected}"
        );
    }

    #[test]
    fn grain_is_grayscale() {
        let s = FilterState {
            tint_intensity: 0.0,
            noise_intensity: 0.4,
            grain_blend: 2,
            ..FilterState::default()
        };
        for px in render_test(&s, 8, 8).chunks_exact(4) {
            assert_eq!(px[0], px[1]);
            assert_eq!(px[1], px[2]);
        }
    }

    #[test]
    fn animation_jitter_changes_the_image() {
        let s = FilterState { noise_intensity: 0.5, ..FilterState::default() };
        let tile = GrainTile::generate();
        let mut a = vec![0u8; 32 * 32 * 4];
        let mut b = vec![0u8; 32 * 32 * 4];
        render(&mut a, 32, 32, 1, &s, &tile, (0, 0));
        render(&mut b, 32, 32, 1, &s, &tile, (17, 42));
        assert_ne!(a, b, "a whole-pixel jitter must move the grain");
    }

    #[test]
    fn short_buffer_is_ignored_instead_of_panicking() {
        let s = FilterState::default();
        let tile = GrainTile::generate();
        let mut small = vec![0u8; 16];
        render(&mut small, 8, 8, 1, &s, &tile, (0, 0));
    }

    /// The cached path must produce the same pixels as a freshly configured one.
    #[test]
    fn cache_is_stable_across_renderer_reuse() {
        let s = FilterState { noise_intensity: 0.2, vignette_intensity: 0.3, ..FilterState::default() };
        let first = render_test(&s, 16, 16);

        let mut renderer = Renderer::new(GrainTile::generate());
        let mut a = vec![0u8; 16 * 16 * 4];
        let mut b = vec![0u8; 16 * 16 * 4];
        renderer.render(&mut a, 16, 16, 1, &s, (0, 0));
        renderer.render(&mut b, 16, 16, 1, &s, (0, 0));
        assert_eq!(a, b);
        assert_eq!(a, first);
    }

    /// A blend mode change must invalidate the cached tables.
    #[test]
    fn changing_the_blend_mode_rebuilds_the_tables() {
        let base = FilterState { noise_intensity: 0.4, ..FilterState::default() };
        let multiply = FilterState { grain_blend: 2, ..base };
        let soft = FilterState { grain_blend: 0, ..base };

        let mut renderer = Renderer::new(GrainTile::generate());
        let mut a = vec![0u8; 16 * 16 * 4];
        let mut b = vec![0u8; 16 * 16 * 4];
        renderer.render(&mut a, 16, 16, 1, &soft, (0, 0));
        renderer.render(&mut b, 16, 16, 1, &multiply, (0, 0));

        assert_eq!(a, render_test(&soft, 16, 16));
        assert_eq!(b, render_test(&multiply, 16, 16));
        assert_ne!(a, b);
    }
}
