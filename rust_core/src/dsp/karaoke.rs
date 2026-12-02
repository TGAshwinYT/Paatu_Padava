use super::biquad::{BiquadFilter, FilterKind};

/// Mid/Side stereo vocal reducer.
///
/// Extracts `mid = (L + R) * 0.5` and `side = (L - R) * 0.5`, isolates the
/// vocal center band (300 Hz - 3.4 kHz) on `mid`, and attenuates it while
/// preserving sub-bass (< 200 Hz) and stereo side energy.
#[derive(Clone, Debug)]
pub struct KaraokeProcessor {
    strength: f32,
    sample_rate: u32,
    vocal_hp: BiquadFilter,
    vocal_lp: BiquadFilter,
}

impl Default for KaraokeProcessor {
    fn default() -> Self {
        Self::new(44100)
    }
}

impl KaraokeProcessor {
    pub fn new(sample_rate: u32) -> Self {
        let mut proc = Self {
            strength: 0.0,
            sample_rate: sample_rate.max(8000),
            vocal_hp: BiquadFilter::identity(),
            vocal_lp: BiquadFilter::identity(),
        };
        proc.reconfigure(sample_rate);
        proc
    }

    pub fn set_strength(&mut self, strength: f32) {
        self.strength = if strength.is_finite() {
            strength.clamp(0.0, 1.0)
        } else {
            0.0
        };
    }

    pub fn ensure_sample_rate(&mut self, sample_rate: u32) {
        let sr = sample_rate.max(8000);
        if sr != self.sample_rate {
            self.reconfigure(sr);
        }
    }

    fn reconfigure(&mut self, sample_rate: u32) {
        self.sample_rate = sample_rate.max(8000);
        // 300 Hz high-pass ensures sub-bass (< 200 Hz) is excluded from attenuation.
        self.vocal_hp
            .configure(FilterKind::HighPass, self.sample_rate, 300.0, 0.707, 0.0);
        // 3.4 kHz low-pass limits attenuation to the primary vocal presence band.
        self.vocal_lp
            .configure(FilterKind::LowPass, self.sample_rate, 3400.0, 0.707, 0.0);
    }

    #[inline(always)]
    pub fn process_stereo(&mut self, left: f32, right: f32) -> (f32, f32) {
        if self.strength <= 0.001 {
            return (left, right);
        }
        let mid = (left + right) * 0.5;
        let side = (left - right) * 0.5;

        let vocal_band = self.vocal_lp.process(self.vocal_hp.process(mid));
        let mid_out = mid - (self.strength * vocal_band);

        (mid_out + side, mid_out - side)
    }
}
