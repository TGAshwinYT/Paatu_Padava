use super::biquad::EqualizerBank;
use super::karaoke::KaraokeProcessor;
use super::limiter::SoftLimiter;

/// Real-time safe DSP pipeline combining Parametric EQ, Karaoke Vocal Reducer,
/// and Soft Limiter. Performs zero heap allocations in `process_interleaved_f32`.
#[derive(Clone, Debug)]
pub struct DspPipeline {
    sample_rate: u32,
    eq: EqualizerBank,
    karaoke: KaraokeProcessor,
    limiter: SoftLimiter,
    stereo_balance: f32,
}

impl Default for DspPipeline {
    fn default() -> Self {
        Self::new(44100)
    }
}

impl DspPipeline {
    pub fn new(sample_rate: u32) -> Self {
        let sr = sample_rate.max(8000);
        Self {
            sample_rate: sr,
            eq: EqualizerBank::new(sr),
            karaoke: KaraokeProcessor::new(sr),
            limiter: SoftLimiter::default(),
            stereo_balance: 0.0,
        }
    }

    pub fn set_eq_gains(&mut self, gains_db: &[f32]) {
        self.eq.set_gains(gains_db, self.sample_rate);
    }

    pub fn set_karaoke_strength(&mut self, strength: f32) {
        self.karaoke.set_strength(strength);
    }

    pub fn set_preamp_db(&mut self, preamp_db: f32) {
        self.limiter.set_preamp_db(preamp_db);
    }

    pub fn set_stereo_balance(&mut self, balance: f32) {
        self.stereo_balance = if balance.is_finite() {
            balance.clamp(-1.0, 1.0)
        } else {
            0.0
        };
    }

    /// Process interleaved stereo `[L0, R0, L1, R1, ...]` f32 samples in-place
    /// with zero heap allocations.
    pub fn process_interleaved_f32(&mut self, buffer: &mut [f32], sample_rate: u32) {
        let sr = sample_rate.max(8000);
        self.sample_rate = sr;
        self.eq.ensure_sample_rate(sr);
        self.karaoke.ensure_sample_rate(sr);

        let left_gain = if self.stereo_balance > 0.0 {
            1.0 - self.stereo_balance
        } else {
            1.0
        };
        let right_gain = if self.stereo_balance < 0.0 {
            1.0 + self.stereo_balance
        } else {
            1.0
        };

        for frame in buffer.chunks_exact_mut(2) {
            let l_in = if frame[0].is_finite() { frame[0] } else { 0.0 };
            let r_in = if frame[1].is_finite() { frame[1] } else { 0.0 };

            let (l_eq, r_eq) = self.eq.process_stereo(l_in, r_in);
            let (l_kar, r_kar) = self.karaoke.process_stereo(l_eq, r_eq);

            frame[0] = self.limiter.process_sample(l_kar * left_gain);
            frame[1] = self.limiter.process_sample(r_kar * right_gain);
        }

        // Handle odd trailing sample safely if buffer length is not even.
        if buffer.len() % 2 == 1 {
            if let Some(last) = buffer.last_mut() {
                let s = if last.is_finite() { *last } else { 0.0 };
                *last = self.limiter.process_sample(s);
            }
        }
    }
}
