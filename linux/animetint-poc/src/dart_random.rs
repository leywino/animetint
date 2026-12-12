//! Bit-exact port of the Dart VM's `dart:math` `Random` (MWC, base 2^32).
//!
//! The Android app generates its film-grain tile with `Random(42)`. To keep the
//! Linux overlay pixel-identical, the same generator is reproduced here:
//! Multiply-with-Carry with A = 0xffffda61 (Numerical Recipes 3rd ed., p.348
//! B1) and the Thomas Wang 64-bit seed mix, exactly as `_Random` in
//! `dart-sdk/lib/_internal/vm/lib/math_patch.dart`.

/// Thomas Wang 64-bit mix used by Dart's `_setupSeed`.
fn setup_seed(n: u64) -> u64 {
    let mut n = n;
    n = (!n).wrapping_add(n << 21); // n = (n << 21) - n - 1
    n ^= n >> 24;
    n = n.wrapping_mul(265); // (n + (n << 3)) + (n << 8)
    n ^= n >> 14;
    n = n.wrapping_mul(21); // (n + (n << 2)) + (n << 4)
    n ^= n >> 28;
    n = n.wrapping_add(n << 31);
    if n == 0 {
        n = 0x5a17;
    }
    n
}

pub struct DartRandom {
    state: u64,
}

impl DartRandom {
    pub fn new(seed: i64) -> Self {
        let mut random = Self { state: setup_seed(seed as u64) };
        // `factory Random(seed)` cranks four times to distribute the seed bits:
        // "Crank a couple of times to distribute the seed bits a bit further."
        for _ in 0..4 {
            random.next_state();
        }
        random
    }

    fn next_state(&mut self) {
        const A: u64 = 0xffff_da61;
        let state_lo = self.state & 0xFFFF_FFFF;
        let state_hi = self.state >> 32;
        self.state = A.wrapping_mul(state_lo).wrapping_add(state_hi);
    }

    /// Dart `nextInt(max)`. `max` must be positive and <= 2^32.
    pub fn next_int(&mut self, max: u32) -> u32 {
        const POW2_32: u64 = 1 << 32;
        debug_assert!(max > 0);
        if max & max.wrapping_neg() == max {
            // Fast case for powers of two.
            self.next_state();
            return (self.state & 0xFFFF_FFFF) as u32 & (max - 1);
        }
        loop {
            self.next_state();
            let rnd32 = (self.state & 0xFFFF_FFFF) as u32;
            let result = rnd32 % max;
            // Dart: while ((rnd32 - result + max) > _POW2_32)
            if (rnd32 as u64 - result as u64 + max as u64) <= POW2_32 {
                return result;
            }
        }
    }

    /// Dart `nextDouble()`: two `nextInt` calls combined into 53 bits.
    pub fn next_double(&mut self) -> f64 {
        const POW2_53: f64 = (1u64 << 53) as f64;
        const POW2_27: f64 = (1u64 << 27) as f64;
        ((self.next_int(1 << 26) as f64) * POW2_27 + self.next_int(1 << 27) as f64) / POW2_53
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Values printed by `reference/grain_reference.dart` on the real Dart VM.
    const DART_DOUBLES: [f64; 10] = [
        0.15092545597797424,
        0.60414797253612174,
        0.66168101578706473,
        0.22099135988876351,
        0.79044033215233522,
        0.16057204478712750,
        0.41155701373558740,
        0.17261239808843531,
        0.20585882119622589,
        0.57411920225324820,
    ];

    #[test]
    fn next_double_matches_dart_vm() {
        let mut r = DartRandom::new(42);
        for (i, expected) in DART_DOUBLES.iter().enumerate() {
            let got = r.next_double();
            assert_eq!(
                got, *expected,
                "nextDouble #{i} diverged: rust={got:?} dart={expected:?}"
            );
        }
    }
}
