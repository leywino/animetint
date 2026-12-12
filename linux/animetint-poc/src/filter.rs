//! The seven-value filter model, mirroring `lib/models/filter_state.dart`,
//! `lib/models/filter_limits.dart` and `lib/models/grain_blend_mode.dart`
//! exactly: same defaults, same ranges, same clamping and tolerance rules.

pub const DEFAULT_TINT_COLOR: u32 = 0xFFFF_B74D;
pub const DEFAULT_TINT_INTENSITY: f32 = 0.15;
pub const DEFAULT_NOISE_INTENSITY: f32 = 0.10;
pub const DEFAULT_GRAIN_SCALE: f32 = 1.2;
pub const DEFAULT_VIGNETTE_INTENSITY: f32 = 0.1;

pub const MIN_TINT_INTENSITY: f32 = 0.0;
pub const MAX_TINT_INTENSITY: f32 = 0.85;
pub const MIN_NOISE_INTENSITY: f32 = 0.0;
pub const MAX_NOISE_INTENSITY: f32 = 0.60;
pub const MIN_GRAIN_SCALE: f32 = 0.5;
pub const MAX_GRAIN_SCALE: f32 = 3.0;
pub const MIN_VIGNETTE_INTENSITY: f32 = 0.0;
pub const MAX_VIGNETTE_INTENSITY: f32 = 1.0;

/// Below this a layer is not painted at all (matches the Dart getters).
pub const VISIBLE_EPSILON: f32 = 0.001;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum BlendMode {
    SoftLight,
    Overlay,
    Multiply,
    Screen,
}

impl BlendMode {
    pub fn from_index(index: u8) -> Self {
        match index {
            1 => BlendMode::Overlay,
            2 => BlendMode::Multiply,
            3 => BlendMode::Screen,
            _ => BlendMode::SoftLight,
        }
    }

    pub fn parse(name: &str) -> Option<Self> {
        match name.to_ascii_lowercase().as_str() {
            "soft" | "softlight" | "soft-light" => Some(BlendMode::SoftLight),
            "contrast" | "overlay" => Some(BlendMode::Overlay),
            "dark" | "multiply" => Some(BlendMode::Multiply),
            "light" | "screen" => Some(BlendMode::Screen),
            _ => None,
        }
    }

    pub fn name(self) -> &'static str {
        match self {
            BlendMode::SoftLight => "soft-light",
            BlendMode::Overlay => "overlay",
            BlendMode::Multiply => "multiply",
            BlendMode::Screen => "screen",
        }
    }

    /// The blend function B(Cd, Cs) for one channel, in non-premultiplied 0..1.
    /// Skia/PDF definitions, identical to Flutter's `BlendMode` values.
    #[inline]
    pub fn channel(self, d: f32, s: f32) -> f32 {
        match self {
            BlendMode::Multiply => s * d,
            BlendMode::Screen => s + d - s * d,
            BlendMode::Overlay => {
                if d <= 0.5 {
                    2.0 * s * d
                } else {
                    1.0 - 2.0 * (1.0 - s) * (1.0 - d)
                }
            }
            BlendMode::SoftLight => {
                if s <= 0.5 {
                    d - (1.0 - 2.0 * s) * d * (1.0 - d)
                } else {
                    let dd = if d <= 0.25 { ((16.0 * d - 12.0) * d + 4.0) * d } else { d.sqrt() };
                    d + (2.0 * s - 1.0) * (dd - d)
                }
            }
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub struct FilterState {
    pub tint_color: u32,
    pub tint_intensity: f32,
    pub noise_intensity: f32,
    pub grain_scale: f32,
    pub animate_grain: bool,
    pub grain_blend: u8,
    pub vignette_intensity: f32,
}

impl Default for FilterState {
    fn default() -> Self {
        Self {
            tint_color: DEFAULT_TINT_COLOR,
            tint_intensity: DEFAULT_TINT_INTENSITY,
            noise_intensity: DEFAULT_NOISE_INTENSITY,
            grain_scale: DEFAULT_GRAIN_SCALE,
            animate_grain: false,
            grain_blend: 0,
            vignette_intensity: DEFAULT_VIGNETTE_INTENSITY,
        }
    }
}

impl FilterState {
    pub fn sanitized(mut self) -> Self {
        self.tint_color &= 0xFFFF_FFFF;
        self.tint_intensity = clamp_or(self.tint_intensity, MIN_TINT_INTENSITY, MAX_TINT_INTENSITY, DEFAULT_TINT_INTENSITY);
        self.noise_intensity = clamp_or(self.noise_intensity, MIN_NOISE_INTENSITY, MAX_NOISE_INTENSITY, DEFAULT_NOISE_INTENSITY);
        self.grain_scale = clamp_or(self.grain_scale, MIN_GRAIN_SCALE, MAX_GRAIN_SCALE, DEFAULT_GRAIN_SCALE);
        self.vignette_intensity =
            clamp_or(self.vignette_intensity, MIN_VIGNETTE_INTENSITY, MAX_VIGNETTE_INTENSITY, DEFAULT_VIGNETTE_INTENSITY);
        self.grain_blend = self.grain_blend.min(3);
        self
    }

    pub fn blend(&self) -> BlendMode {
        BlendMode::from_index(self.grain_blend)
    }

    pub fn tint_rgb(&self) -> [f32; 3] {
        [
            ((self.tint_color >> 16) & 0xFF) as f32 / 255.0,
            ((self.tint_color >> 8) & 0xFF) as f32 / 255.0,
            (self.tint_color & 0xFF) as f32 / 255.0,
        ]
    }

    pub fn has_visible_tint(&self) -> bool {
        self.tint_intensity > VISIBLE_EPSILON
    }

    pub fn has_visible_grain(&self) -> bool {
        self.noise_intensity > VISIBLE_EPSILON
    }

    pub fn has_visible_vignette(&self) -> bool {
        self.vignette_intensity > VISIBLE_EPSILON
    }

    /// `FilterState.approxEquals`: intensities round-trip through 32-bit floats,
    /// so equality is a tolerance, not `==`. Used by the daemon's preset
    /// matching; the PoC itself does not compare states yet.
    #[allow(dead_code)]
    pub fn approx_equals(&self, other: &Self) -> bool {
        self.tint_color == other.tint_color
            && self.animate_grain == other.animate_grain
            && self.grain_blend == other.grain_blend
            && close(self.tint_intensity, other.tint_intensity)
            && close(self.noise_intensity, other.noise_intensity)
            && close(self.grain_scale, other.grain_scale)
            && close(self.vignette_intensity, other.vignette_intensity)
    }
}

#[allow(dead_code)]
fn close(a: f32, b: f32) -> bool {
    (a - b).abs() < 0.0005
}

fn clamp_or(value: f32, min: f32, max: f32, fallback: f32) -> f32 {
    if value.is_finite() {
        value.clamp(min, max)
    } else {
        fallback
    }
}

/// Parses `#RRGGBB` / `RRGGBB` / `AARRGGBB` into an ARGB value.
pub fn parse_hex_color(text: &str) -> Option<u32> {
    let t = text.trim().trim_start_matches('#');
    let value = u32::from_str_radix(t, 16).ok()?;
    match t.len() {
        6 => Some(0xFF00_0000 | value),
        8 => Some(value),
        _ => None,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn defaults_match_the_dart_model() {
        let s = FilterState::default();
        assert_eq!(s.tint_color, 0xFFFF_B74D);
        assert_eq!(s.tint_intensity, 0.15);
        assert_eq!(s.noise_intensity, 0.08);
        assert_eq!(s.grain_scale, 1.0);
        assert!(!s.animate_grain);
        assert_eq!(s.grain_blend, 0);
        assert_eq!(s.vignette_intensity, 0.0);
    }

    #[test]
    fn ranges_match_filter_limits() {
        let s = FilterState {
            tint_intensity: 5.0,
            noise_intensity: -1.0,
            grain_scale: 99.0,
            vignette_intensity: 4.0,
            grain_blend: 9,
            ..FilterState::default()
        }
        .sanitized();
        assert_eq!(s.tint_intensity, MAX_TINT_INTENSITY);
        assert_eq!(s.noise_intensity, MIN_NOISE_INTENSITY);
        assert_eq!(s.grain_scale, MAX_GRAIN_SCALE);
        assert_eq!(s.vignette_intensity, MAX_VIGNETTE_INTENSITY);
        assert_eq!(s.grain_blend, 3);
    }

    #[test]
    fn nan_falls_back_to_defaults() {
        let s = FilterState { tint_intensity: f32::NAN, ..FilterState::default() }.sanitized();
        assert_eq!(s.tint_intensity, DEFAULT_TINT_INTENSITY);
    }

    #[test]
    fn approx_equality_tolerates_float_storage() {
        let a = FilterState { tint_intensity: 0.2, ..FilterState::default() };
        let b = FilterState { tint_intensity: 0.20004, ..FilterState::default() };
        assert!(a.approx_equals(&b));
        let c = FilterState { tint_intensity: 0.21, ..FilterState::default() };
        assert!(!a.approx_equals(&c));
    }

    #[test]
    fn blend_formulas_match_reference_values() {
        // multiply and screen are exact.
        assert_eq!(BlendMode::Multiply.channel(0.5, 0.5), 0.25);
        assert_eq!(BlendMode::Screen.channel(0.5, 0.5), 0.75);
        // soft light: s=0 -> d^2, s=1 -> D(d)
        assert!((BlendMode::SoftLight.channel(0.5, 0.0) - 0.25).abs() < 1e-6);
        assert!((BlendMode::SoftLight.channel(0.5, 1.0) - 0.5f32.sqrt()).abs() < 1e-6);
        assert!((BlendMode::SoftLight.channel(0.1, 1.0) - (((16.0 * 0.1 - 12.0) * 0.1 + 4.0) * 0.1)).abs() < 1e-6);
        // overlay is multiply on the dark side, screen on the light side.
        assert_eq!(BlendMode::Overlay.channel(0.25, 0.5), 0.25);
        assert_eq!(BlendMode::Overlay.channel(0.75, 0.5), 0.75);
    }

    #[test]
    fn hex_parsing() {
        assert_eq!(parse_hex_color("#FFB74D"), Some(0xFFFF_B74D));
        assert_eq!(parse_hex_color("FFB74D"), Some(0xFFFF_B74D));
        assert_eq!(parse_hex_color("#80FFB74D"), Some(0x80FF_B74D));
        assert_eq!(parse_hex_color("nope"), None);
    }
}
