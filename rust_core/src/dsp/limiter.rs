/// Soft-clipping `tanh` limiter with preamp/makeup gain and safety bounds.
#[derive(Clone, Copy, Debug)]
pub struct SoftLimiter {
    preamp_linear: f32,
    ceiling: f32,
}

impl Default for SoftLimiter {
    fn default() -> Self {
        Self {
            preamp_linear: 1.0,
            ceiling: 0.98,
        }
    }
}

impl SoftLimiter {
    pub fn set_preamp_db(&mut self, db: f32) {
        let clamped = if db.is_finite() {
            db.clamp(-24.0, 24.0)
        } else {
            0.0
        };
        self.preamp_linear = 10.0_f32.powf(clamped / 20.0);
    }

    #[inline(always)]
    pub fn process_sample(&self, sample: f32) -> f32 {
        if !sample.is_finite() {
            return 0.0;
        }
        let driven = sample * self.preamp_linear;
        // Transparent below threshold, smooth tanh saturation above 0.85.
        let abs_v = driven.abs();
        let limited = if abs_v <= 0.85 {
            driven
        } else {
            let excess = (abs_v - 0.85) / (1.0_f32 - 0.85).max(0.01);
            let soft = 0.85 + (self.ceiling - 0.85) * excess.tanh();
            soft.copysign(driven)
        };
        limited.clamp(-1.0, 1.0)
    }
}
