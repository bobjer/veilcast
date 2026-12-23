mod echo;
pub use echo::{vc_echo, vc_echo_free, vc_echo_new, vc_echo_play};
mod call_eyes;
pub use call_eyes::{
    vc_call_elevation, vc_call_eyes, vc_call_eyes_free, vc_call_eyes_new, vc_call_eyes_pose,
    vc_call_eyes_reset,
};
mod expression;
pub use expression::vc_expression;
mod gaze;
pub use gaze::{vc_first_glance, vc_gaze, vc_gaze_mode};
mod fixture;
mod landmarks;
mod loopback;
mod shoulders;
mod sound;
mod video;

pub use fixture::vc_fixture;
pub use landmarks::vc_track;
pub use shoulders::vc_shoulder_contour;
pub use sound::vc_audio;
pub use video::{vc_shoulders_masked, vc_video, vc_video_text};

fn hash(mut x: u64) -> u64 {
    x = x.wrapping_add(0x9e3779b97f4a7c15);
    x = (x ^ (x >> 30)).wrapping_mul(0xbf58476d1ce4e5b9);
    x = (x ^ (x >> 27)).wrapping_mul(0x94d049bb133111eb);
    x ^ (x >> 31)
}
fn rand(seed: u64, n: i64) -> f64 {
    (hash(seed ^ n as u64) >> 11) as f64 / ((1u64 << 53) as f64)
}

const SLOT: f64 = 0.137;
fn tap(seed: u64, slot: i64) -> Option<f64> {
    let group = slot.div_euclid(11);
    if rand(seed ^ 0x786b, group) < 0.27 || rand(seed ^ 0x599a, slot) < 0.23 {
        return None;
    }
    Some(slot as f64 * SLOT + 0.070 * rand(seed, slot))
}
fn strength(x: f32) -> f64 {
    if x.is_finite() {
        x.clamp(0.0, 1.0) as f64
    } else {
        0.0
    }
}

fn frame_len(w: u32, h: u32, stride: u32) -> Option<usize> {
    if w == 0 || h == 0 || w.checked_mul(4)? > stride {
        return None;
    }
    (stride as usize)
        .checked_mul(h as usize)
        .filter(|n| *n <= isize::MAX as usize)
}
#[cfg(test)]
mod tests;
