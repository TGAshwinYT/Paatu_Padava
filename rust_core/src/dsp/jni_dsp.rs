use std::slice;
use std::sync::Mutex;
use jni::objects::{JByteBuffer, JClass, JFloatArray};
use jni::sys::{jfloat, jint, jlong};
use jni::JNIEnv;

use super::pipeline::DspPipeline;

#[no_mangle]
pub extern "system" fn Java_com_tamilgaming_paatupadava_RustAudioProcessor_nativeCreate(
    _env: JNIEnv,
    _cls: JClass,
    sample_rate: jint,
) -> jlong {
    let pipeline = Box::new(Mutex::new(DspPipeline::new(sample_rate.max(8000) as u32)));
    Box::into_raw(pipeline) as jlong
}

#[no_mangle]
pub extern "system" fn Java_com_tamilgaming_paatupadava_RustAudioProcessor_nativeDestroy(
    _env: JNIEnv,
    _cls: JClass,
    handle: jlong,
) {
    if handle != 0 {
        unsafe {
            drop(Box::from_raw(handle as *mut Mutex<DspPipeline>));
        }
    }
}

#[no_mangle]
pub extern "system" fn Java_com_tamilgaming_paatupadava_RustAudioProcessor_nativeSetKaraokeStrength(
    _env: JNIEnv,
    _cls: JClass,
    handle: jlong,
    strength: jfloat,
) {
    if handle == 0 {
        return;
    }
    let mutex = unsafe { &*(handle as *const Mutex<DspPipeline>) };
    if let Ok(mut pipeline) = mutex.lock() {
        pipeline.set_karaoke_strength(strength.clamp(0.0, 1.0));
    }
}

#[no_mangle]
pub extern "system" fn Java_com_tamilgaming_paatupadava_RustAudioProcessor_nativeSetStereoBalance(
    _env: JNIEnv,
    _cls: JClass,
    handle: jlong,
    balance: jfloat,
) {
    if handle == 0 {
        return;
    }
    let mutex = unsafe { &*(handle as *const Mutex<DspPipeline>) };
    if let Ok(mut pipeline) = mutex.lock() {
        pipeline.set_stereo_balance(balance);
    }
}

#[no_mangle]
pub extern "system" fn Java_com_tamilgaming_paatupadava_RustAudioProcessor_nativeSetLoudnessNormalization(
    _env: JNIEnv,
    _cls: JClass,
    handle: jlong,
    enabled: jni::sys::jboolean,
) {
    if handle == 0 {
        return;
    }
    let mutex = unsafe { &*(handle as *const Mutex<DspPipeline>) };
    if let Ok(mut pipeline) = mutex.lock() {
        pipeline.set_loudness_normalization(enabled != 0);
    }
}

#[no_mangle]
pub extern "system" fn Java_com_tamilgaming_paatupadava_RustAudioProcessor_nativeSetEqGains(
    env: JNIEnv,
    _cls: JClass,
    handle: jlong,
    gains: JFloatArray,
) {
    if handle == 0 || gains.is_null() {
        return;
    }
    let mut buf = [0.0f32; 10];
    let len = env.get_array_length(&gains).unwrap_or(0).clamp(0, 10) as usize;
    if len == 0 {
        return;
    }
    if env.get_float_array_region(&gains, 0, &mut buf[..len]).is_ok() {
        let mutex = unsafe { &*(handle as *const Mutex<DspPipeline>) };
        if let Ok(mut pipeline) = mutex.lock() {
            pipeline.set_eq_gains(&buf[..len]);
        }
    }
}

#[no_mangle]
pub extern "system" fn Java_com_tamilgaming_paatupadava_RustAudioProcessor_nativeProcessPcm16(
    env: JNIEnv,
    _cls: JClass,
    handle: jlong,
    buffer: JByteBuffer,
    bytes: jint,
    sample_rate: jint,
) {
    if handle == 0 || bytes <= 0 {
        return;
    }
    let ptr = match env.get_direct_buffer_address(&buffer) {
        Ok(p) if !p.is_null() => p,
        _ => return,
    };
    let cap = env.get_direct_buffer_capacity(&buffer).unwrap_or(0);
    let byte_len = (bytes as usize).min(cap);
    let sample_count = byte_len / 2;
    let frame_samples = sample_count & !1usize; // stereo pairs only
    if frame_samples == 0 {
        return;
    }

    let mutex = unsafe { &*(handle as *const Mutex<DspPipeline>) };
    let mut pipeline = match mutex.lock() {
        Ok(guard) => guard,
        Err(_) => return,
    };
    let pcm_bytes = unsafe { slice::from_raw_parts_mut(ptr, frame_samples * 2) };

    // Process in fixed 512-sample stack chunks with zero heap allocations
    let mut f32_chunk = [0.0f32; 512];
    let mut offset = 0usize;
    while offset < frame_samples {
        let count = (frame_samples - offset).min(512) & !1usize;
        if count == 0 {
            break;
        }
        for i in 0..count {
            let b_idx = (offset + i) * 2;
            let sample_i16 = i16::from_le_bytes([pcm_bytes[b_idx], pcm_bytes[b_idx + 1]]);
            f32_chunk[i] = sample_i16 as f32 / 32768.0;
        }
        pipeline.process_interleaved_f32(&mut f32_chunk[..count], sample_rate.max(8000) as u32);
        for i in 0..count {
            let b_idx = (offset + i) * 2;
            let clamped = (f32_chunk[i] * 32767.0).clamp(-32768.0, 32767.0) as i16;
            let le = clamped.to_le_bytes();
            pcm_bytes[b_idx] = le[0];
            pcm_bytes[b_idx + 1] = le[1];
        }
        offset += count;
    }
}
