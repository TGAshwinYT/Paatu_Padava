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
    normalization_enabled: bool,
    norm_gain: f32,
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
            normalization_enabled: false,
            norm_gain: 1.0,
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

    pub fn set_loudness_normalization(&mut self, enabled: bool) {
        self.normalization_enabled = enabled;
        if !enabled {
            self.norm_gain = 1.0;
        }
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

        if self.normalization_enabled && buffer.len() >= 2 {
            let mut sum_sq = 0.0_f32;
            for &s in buffer.iter() {
                if s.is_finite() {
                    sum_sq += s * s;
                }
            }
            let rms = (sum_sq / buffer.len() as f32).sqrt();
            if rms > 0.001 {
                // Target ~ -14 LUFS (0.20 RMS) with smooth 5% ramp to prevent pumping
                let target_gain = (0.20 / rms).clamp(0.25, 2.0);
                self.norm_gain += (target_gain - self.norm_gain) * 0.05;
            }
        }
        let gain_norm = if self.normalization_enabled { self.norm_gain } else { 1.0 };

        for frame in buffer.chunks_exact_mut(2) {
            let l_in = if frame[0].is_finite() { frame[0] } else { 0.0 };
            let r_in = if frame[1].is_finite() { frame[1] } else { 0.0 };

            let (l_eq, r_eq) = self.eq.process_stereo(l_in, r_in);
            let (l_kar, r_kar) = self.karaoke.process_stereo(l_eq, r_eq);

            frame[0] = self.limiter.process_sample(l_kar * left_gain * gain_norm);
            frame[1] = self.limiter.process_sample(r_kar * right_gain * gain_norm);
        }

        // Handle odd trailing sample safely if buffer length is not even.
        if buffer.len() % 2 == 1 {
            if let Some(last) = buffer.last_mut() {
                let s = if last.is_finite() { *last } else { 0.0 };
                *last = self.limiter.process_sample(s);
            }
        }
    }

    /// Zero-copy equal-power crossfade between `outgoing` (modified in-place)
    /// and `incoming` PCM buffers at normalized `progress` (`0.0..=1.0`).
    pub fn crossfade_interleaved_f32(outgoing: &mut [f32], incoming: &[f32], progress: f32) {
        let t = if progress.is_finite() { progress.clamp(0.0, 1.0) } else { 0.0 };
        let angle = t * core::f32::consts::FRAC_PI_2;
        let out_gain = angle.cos();
        let in_gain = angle.sin();
        let len = outgoing.len().min(incoming.len());
        for i in 0..len {
            let a = if outgoing[i].is_finite() { outgoing[i] } else { 0.0 };
            let b = if incoming[i].is_finite() { incoming[i] } else { 0.0 };
            outgoing[i] = a * out_gain + b * in_gain;
        }
    }
}
