use crate::{hash, rand, strength, tap, SLOT};
use std::f64::consts::TAU;

// A short attack, soundboard resonance and lighter upstroke. Stateless noise
// taps make the same samples appear on either side of an audio buffer split.
fn stroke(age: f64, sample: i64, color: u64, hz: f64, rate: f64) -> f64 {
    if !(0.0..0.095).contains(&age) {
        return 0.0;
    }
    let white = |j| rand(color, j) * 2.0 - 1.0;
    let hop = (rate / 16000.0).round().max(1.) as i64;
    let transient =
        (white(sample) + white(sample - hop) - white(sample - 2 * hop) - white(sample - 3 * hop))
            * 0.34;
    let body = (TAU * hz * age).sin() * 0.41 + (TAU * hz * 0.311 * age).sin() * 0.31;
    (age * 2800.).min(1.) * ((-age * 92.).exp() * body + (-age * 245.).exp() * transient)
}

/// Mixes a synthetic keyboard into interleaved normalized audio without allocations.
///
/// # Safety
/// `samples` points to an exclusively writable array of `frames * channels` initialized f32 values.
#[no_mangle]
pub unsafe extern "C" fn vc_audio(
    samples: *mut f32,
    frames: u32,
    channels: u32,
    sample_rate: u32,
    seconds: f64,
    seed: u64,
    amount: f32,
) {
    let a = strength(amount);
    if samples.is_null()
        || !(1..=64).contains(&channels)
        || !(8000..=384000).contains(&sample_rate)
        || a == 0.
        || !seconds.is_finite()
        || seconds.abs() > 1e10
    {
        return;
    }
    let Some(len) = (frames as usize)
        .checked_mul(channels as usize)
        .filter(|n| *n <= isize::MAX as usize / 4)
    else {
        return;
    };
    let data = unsafe { std::slice::from_raw_parts_mut(samples, len) };
    let rate = sample_rate as f64;
    let origin = (seconds * rate).round() as i64;
    let first = ((origin as f64 / rate) / SLOT).floor() as i64 - 2;
    let last = (((origin + frames as i64) as f64 / rate) / SLOT).floor() as i64;
    for s in first..=last {
        let Some(start) = tap(seed, s) else { continue };
        let color = hash(seed ^ s as u64);
        let hz = 880. + 1220. * rand(color, 1);
        let release = 0.042 + 0.036 * rand(color, 2);
        let gain = (0.062 + 0.053 * rand(color, 3)) * a * (0.48 + a);
        let begin = ((start * rate).floor() as i64 - origin).max(0);
        let end = (((start + 0.18) * rate).ceil() as i64 - origin).min(frames as i64);
        for i in begin..end {
            let sample = origin + i;
            let d = sample as f64 / rate - start;
            let value = gain
                * (stroke(d, sample, color, hz, rate)
                    + 0.36 * stroke(d - release, sample, !color, hz * 1.22, rate));
            let offset = i as usize * channels as usize;
            for x in &mut data[offset..offset + channels as usize] {
                *x = (*x + value as f32).clamp(-1., 1.);
            }
        }
    }
}
