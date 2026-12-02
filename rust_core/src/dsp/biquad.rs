use std::f64::consts::PI;

pub const MAX_EQ_BANDS: usize = 10;

/// Standard 5-band and 10-band center frequencies (Hz).
pub const FREQS_5_BAND: [f32; 5] = [60.0, 230.0, 910.0, 3600.0, 14000.0];
pub const FREQS_10_BAND: [f32; 10] = [
    31.25, 62.5, 125.0, 250.0, 500.0, 1000.0, 2000.0, 4000.0, 8000.0, 16000.0,
];

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum FilterKind {
    Peaking,
    LowShelf,
    HighShelf,
    LowPass,
    HighPass,
}

/// Direct Form II Transposed RBJ-cookbook biquad filter (f64 coefficients, f32 sample path).
#[derive(Clone, Copy, Debug)]
pub struct BiquadFilter {
    b0: f64,
    b1: f64,
    b2: f64,
    a1: f64,
    a2: f64,
    z1: f64,
    z2: f64,
}

impl Default for BiquadFilter {
    fn default() -> Self {
        Self::identity()
    }
}

impl BiquadFilter {
    pub const fn identity() -> Self {
        Self {
            b0: 1.0,
            b1: 0.0,
            b2: 0.0,
            a1: 0.0,
            a2: 0.0,
            z1: 0.0,
            z2: 0.0,
        }
    }

    pub fn reset(&mut self) {
        self.z1 = 0.0;
        self.z2 = 0.0;
    }

    /// Recompute RBJ biquad coefficients without allocating.
    pub fn configure(&mut self, kind: FilterKind, sample_rate: u32, freq_hz: f32, q: f32, gain_db: f32) {
        let sr = (sample_rate as f64).max(8000.0);
        let f0 = (freq_hz as f64).clamp(10.0, sr * 0.45);
        let q = (q as f64).max(0.1);
        let w0 = 2.0 * PI * f0 / sr;
        let cos_w0 = w0.cos();
        let sin_w0 = w0.sin();
        let alpha = sin_w0 / (2.0 * q);
        let a = 10.0_f64.powf((gain_db as f64) / 40.0);

        let (b0, b1, b2, a0, a1, a2) = match kind {
            FilterKind::Peaking => (
                1.0 + alpha * a,
                -2.0 * cos_w0,
                1.0 - alpha * a,
                1.0 + alpha / a,
                -2.0 * cos_w0,
                1.0 - alpha / a,
            ),
            FilterKind::LowShelf => {
                let two_sqrt_a_alpha = 2.0 * a.sqrt() * alpha;
                (
                    a * ((a + 1.0) - (a - 1.0) * cos_w0 + two_sqrt_a_alpha),
                    2.0 * a * ((a - 1.0) - (a + 1.0) * cos_w0),
                    a * ((a + 1.0) - (a - 1.0) * cos_w0 - two_sqrt_a_alpha),
                    (a + 1.0) + (a - 1.0) * cos_w0 + two_sqrt_a_alpha,
                    -2.0 * ((a - 1.0) + (a + 1.0) * cos_w0),
                    (a + 1.0) + (a - 1.0) * cos_w0 - two_sqrt_a_alpha,
                )
            }
            FilterKind::HighShelf => {
                let two_sqrt_a_alpha = 2.0 * a.sqrt() * alpha;
                (
                    a * ((a + 1.0) + (a - 1.0) * cos_w0 + two_sqrt_a_alpha),
                    -2.0 * a * ((a - 1.0) + (a + 1.0) * cos_w0),
                    a * ((a + 1.0) + (a - 1.0) * cos_w0 - two_sqrt_a_alpha),
                    (a + 1.0) - (a - 1.0) * cos_w0 + two_sqrt_a_alpha,
                    2.0 * ((a - 1.0) - (a + 1.0) * cos_w0),
                    (a + 1.0) - (a - 1.0) * cos_w0 - two_sqrt_a_alpha,
                )
            }
            FilterKind::LowPass => (
                (1.0 - cos_w0) * 0.5,
                1.0 - cos_w0,
                (1.0 - cos_w0) * 0.5,
                1.0 + alpha,
                -2.0 * cos_w0,
                1.0 - alpha,
            ),
            FilterKind::HighPass => (
                (1.0 + cos_w0) * 0.5,
                -(1.0 + cos_w0),
                (1.0 + cos_w0) * 0.5,
                1.0 + alpha,
                -2.0 * cos_w0,
                1.0 - alpha,
            ),
        };

        let inv_a0 = 1.0 / a0;
        self.b0 = b0 * inv_a0;
        self.b1 = b1 * inv_a0;
        self.b2 = b2 * inv_a0;
        self.a1 = a1 * inv_a0;
        self.a2 = a2 * inv_a0;
    }

    #[inline(always)]
    pub fn process(&mut self, x: f32) -> f32 {
        let xd = x as f64;
        let y = self.b0 * xd + self.z1;
        self.z1 = self.b1 * xd - self.a1 * y + self.z2;
        self.z2 = self.b2 * xd - self.a2 * y;
        y as f32
    }
}

/// Fixed-size stereo parametric EQ bank (5-band or 10-band, zero heap allocations).
#[derive(Clone, Debug)]
pub struct EqualizerBank {
    active_bands: usize,
    sample_rate: u32,
    gains_db: [f32; MAX_EQ_BANDS],
    left: [BiquadFilter; MAX_EQ_BANDS],
    right: [BiquadFilter; MAX_EQ_BANDS],
}

impl Default for EqualizerBank {
    fn default() -> Self {
        Self::new(44100)
    }
}

impl EqualizerBank {
    pub fn new(sample_rate: u32) -> Self {
        let mut bank = Self {
            active_bands: 5,
            sample_rate: sample_rate.max(8000),
            gains_db: [0.0; MAX_EQ_BANDS],
            left: [BiquadFilter::identity(); MAX_EQ_BANDS],
            right: [BiquadFilter::identity(); MAX_EQ_BANDS],
        };
        bank.reconfigure(sample_rate);
        bank
    }

    pub fn set_gains(&mut self, gains: &[f32], sample_rate: u32) {
        let count = gains.len().clamp(0, MAX_EQ_BANDS);
        self.active_bands = if count > 5 { 10 } else { 5 };
        self.gains_db = [0.0; MAX_EQ_BANDS];
        for (i, &g) in gains.iter().take(MAX_EQ_BANDS).enumerate() {
            self.gains_db[i] = if g.is_finite() { g.clamp(-24.0, 24.0) } else { 0.0 };
        }
        self.reconfigure(sample_rate);
    }

    pub fn ensure_sample_rate(&mut self, sample_rate: u32) {
        let sr = sample_rate.max(8000);
        if sr != self.sample_rate {
            self.reconfigure(sr);
        }
    }

    fn reconfigure(&mut self, sample_rate: u32) {
        self.sample_rate = sample_rate.max(8000);
        let freqs: &[f32] = if self.active_bands > 5 {
            &FREQS_10_BAND
        } else {
            &FREQS_5_BAND
        };

        for (i, &freq) in freqs.iter().enumerate() {
            let kind = if i == 0 {
                FilterKind::LowShelf
            } else if i + 1 == freqs.len() {
                FilterKind::HighShelf
            } else {
                FilterKind::Peaking
            };
            let gain = self.gains_db[i];
            self.left[i].configure(kind, self.sample_rate, freq, 1.0, gain);
            self.right[i].configure(kind, self.sample_rate, freq, 1.0, gain);
        }
    }

    #[inline(always)]
    pub fn process_stereo(&mut self, left_sample: f32, right_sample: f32) -> (f32, f32) {
        let mut l = left_sample;
        let mut r = right_sample;
        let bands = self.active_bands;
        for i in 0..bands {
            if self.gains_db[i].abs() > 0.01 {
                l = self.left[i].process(l);
                r = self.right[i].process(r);
            }
        }
        (l, r)
    }
}
