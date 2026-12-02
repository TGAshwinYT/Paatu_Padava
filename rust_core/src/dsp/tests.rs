use std::f32::consts::PI;

use super::pipeline::DspPipeline;

fn rms(samples: &[f32]) -> f32 {
    if samples.is_empty() {
        return 0.0;
    }
    let sum_sq: f32 = samples.iter().map(|s| s * s).sum();
    (sum_sq / samples.len() as f32).sqrt()
}

fn generate_mono_sine_stereo(freq_hz: f32, sample_rate: u32, frames: usize, amp: f32) -> Vec<f32> {
    let mut buf = Vec::with_capacity(frames * 2);
    for n in 0..frames {
        let t = n as f32 / sample_rate as f32;
        let s = amp * (2.0 * PI * freq_hz * t).sin();
        buf.push(s);
        buf.push(s);
    }
    buf
}

#[test]
fn silence_in_equals_silence_out() {
    let mut dsp = DspPipeline::new(44100);
    dsp.set_eq_gains(&[6.0, -3.0, 2.0, 4.0, 8.0]);
    dsp.set_karaoke_strength(1.0);

    let mut buf = vec![0.0_f32; 1024];
    dsp.process_interleaved_f32(&mut buf, 44100);
    assert!(buf.iter().all(|&s| s == 0.0));
}

#[test]
fn extreme_boost_produces_no_nan_inf_and_stays_within_unit_bounds() {
    let mut dsp = DspPipeline::new(48000);
    dsp.set_eq_gains(&[24.0, 24.0, 24.0, 24.0, 24.0, 24.0, 24.0, 24.0, 24.0, 24.0]);
    dsp.set_preamp_db(18.0);

    let mut buf = generate_mono_sine_stereo(1000.0, 48000, 2048, 0.9);
    dsp.process_interleaved_f32(&mut buf, 48000);

    for &s in &buf {
        assert!(s.is_finite(), "DSP produced non-finite sample: {s}");
        assert!((-1.0..=1.0).contains(&s), "Sample out of [-1.0, 1.0]: {s}");
    }
}

#[test]
fn karaoke_attenuates_vocal_band_while_preserving_sub_bass() {
    let sr = 44100;
    let frames = 4096;

    let mut vocal = generate_mono_sine_stereo(1000.0, sr, frames, 0.5);
    let vocal_in_rms = rms(&vocal);

    let mut bass = generate_mono_sine_stereo(80.0, sr, frames, 0.5);
    let bass_in_rms = rms(&bass);

    let mut dsp_vocal = DspPipeline::new(sr);
    dsp_vocal.set_karaoke_strength(1.0);
    dsp_vocal.process_interleaved_f32(&mut vocal, sr);

    let mut dsp_bass = DspPipeline::new(sr);
    dsp_bass.set_karaoke_strength(1.0);
    dsp_bass.process_interleaved_f32(&mut bass, sr);

    // Measure steady-state tail (second half after filter transient settles).
    let vocal_out_rms = rms(&vocal[vocal.len() / 2..]);
    let bass_out_rms = rms(&bass[bass.len() / 2..]);

    assert!(
        vocal_out_rms < vocal_in_rms * 0.25,
        "1 kHz vocal should be strongly attenuated (in={vocal_in_rms}, out={vocal_out_rms})"
    );
    assert!(
        bass_out_rms > bass_in_rms * 0.80,
        "80 Hz sub-bass should be preserved (in={bass_in_rms}, out={bass_out_rms})"
    );
}
