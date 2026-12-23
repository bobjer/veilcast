use crate::{frame_len, strength};

struct Eye {
    rect: [f32; 4],
    mark: [f32; 4],
    pixels: Vec<u8>,
    x: usize,
    y: usize,
    w: usize,
    h: usize,
}
#[derive(Default)]
pub struct CallEyes {
    eyes: Option<[Eye; 2]>,
    captured: f64,
    blink: bool,
    nod: f32,
    last: Option<f64>,
    size: (u32, u32),
    center: (f32, f32),
    distance: f32,
    pose: Option<[f32; 5]>,
    angle: f32,
    light: f32,
}

#[no_mangle]
pub extern "C" fn vc_call_eyes_new() -> *mut CallEyes {
    Box::into_raw(Box::default())
}
/// # Safety
/// `state` must be null or a live pointer returned by `vc_call_eyes_new`, freed once.
#[no_mangle]
pub unsafe extern "C" fn vc_call_eyes_free(state: *mut CallEyes) {
    if !state.is_null() {
        drop(unsafe { Box::from_raw(state) });
    }
}
/// # Safety
/// `state` must be null or a live, exclusively accessed call-eyes state.
#[no_mangle]
pub unsafe extern "C" fn vc_call_eyes_reset(state: *mut CallEyes) {
    if let Some(s) = unsafe { state.as_mut() } {
        *s = CallEyes::default();
    }
}

fn valid(r: &[f32], w: u32, h: u32) -> bool {
    r.iter().all(|v| v.is_finite())
        && r[2] >= 8.
        && r[3] >= 1.
        && r[0] - r[2] * 0.5 >= 0.
        && r[1] - r[3] * 0.5 >= 0.
        && r[0] + r[2] * 0.5 <= (w - 1) as f32
        && r[1] + r[3] * 0.5 <= (h - 1) as f32
}
fn capture(p: &[u8], stride: usize, r: &[f32], m: &[f32]) -> Eye {
    let x = (r[0] - r[2] * 0.5).floor() as usize;
    // Include a narrow rim above and below the lid for a feathered transition.
    let y = (r[1] - r[3] * 0.88).max(0.).floor() as usize;
    let w = (r[0] + r[2] * 0.5).ceil() as usize - x + 1;
    let h = ((r[1] + r[3] * 0.88).ceil() as usize + 1).min(p.len() / stride) - y;
    let mut pixels = Vec::with_capacity(w * h * 4);
    for row in y..y + h {
        pixels.extend_from_slice(&p[row * stride + x * 4..row * stride + (x + w) * 4]);
    }
    Eye {
        rect: r.try_into().unwrap(),
        mark: m.try_into().unwrap(),
        pixels,
        x,
        y,
        w,
        h,
    }
}
/// Restores recent open-eye texture for a sustained downward head movement.
/// # Safety
/// State must be live and exclusive; frame is writable for stride * height bytes,
/// marks is a separate writable 12-float array and lids a separate writable 8-float array.
#[no_mangle]
pub unsafe extern "C" fn vc_call_eyes(
    state: *mut CallEyes,
    bgra: *mut u8,
    width: u32,
    height: u32,
    stride: u32,
    seconds: f64,
    marks: *mut f32,
    lids: *mut f32,
    amount: f32,
) -> f32 {
    unsafe {
        call_eyes_impl(
            state, bgra, width, height, stride, seconds, marks, lids, amount, None,
        )
    }
}

/// Pose is [nose x, nose y, face width] in frame pixels, then yaw and pitch in radians.
/// # Safety
/// Buffers follow vc_call_eyes; pose is a readable separate array of five floats.
#[no_mangle]
pub unsafe extern "C" fn vc_call_eyes_pose(
    state: *mut CallEyes,
    bgra: *mut u8,
    width: u32,
    height: u32,
    stride: u32,
    seconds: f64,
    marks: *mut f32,
    lids: *mut f32,
    amount: f32,
    pose: *const f32,
) -> f32 {
    if pose.is_null() {
        return 0.;
    }
    let values = unsafe { std::slice::from_raw_parts(pose, 5) };
    if !values.iter().all(|x| x.is_finite()) || values[2] < 8. {
        return 0.;
    }
    let values: [f32; 5] = values.try_into().unwrap();
    unsafe {
        call_eyes_impl(
            state,
            bgra,
            width,
            height,
            stride,
            seconds,
            marks,
            lids,
            amount,
            Some(values),
        )
    }
}

#[allow(clippy::too_many_arguments)]
unsafe fn call_eyes_impl(
    state: *mut CallEyes,
    bgra: *mut u8,
    width: u32,
    height: u32,
    stride: u32,
    seconds: f64,
    marks: *mut f32,
    lids: *mut f32,
    amount: f32,
    pose: Option<[f32; 5]>,
) -> f32 {
    let Some(s) = (unsafe { state.as_mut() }) else {
        return 0.;
    };
    let Some(len) = frame_len(width, height, stride) else {
        *s = CallEyes::default();
        return 0.;
    };
    if bgra.is_null() || marks.is_null() || lids.is_null() || !seconds.is_finite() {
        *s = CallEyes::default();
        return 0.;
    }
    let pixels = unsafe { std::slice::from_raw_parts_mut(bgra, len) };
    let marks = unsafe { std::slice::from_raw_parts_mut(marks, 12) };
    let lids = unsafe { std::slice::from_raw_parts_mut(lids, 8) };
    if s.last.is_some_and(|t| seconds <= t || seconds - t > 0.35)
        || (s.last.is_some() && s.size != (width, height))
    {
        *s = CallEyes::default();
    }
    s.last = Some(seconds);
    s.size = (width, height);
    if !valid(&lids[..4], width, height) || !valid(&lids[4..], width, height) {
        *s = CallEyes::default();
        return 0.;
    }
    let center = ((lids[0] + lids[4]) * 0.5, (lids[1] + lids[5]) * 0.5);
    let dist = ((lids[4] - lids[0]).powi(2) + (lids[5] - lids[1]).powi(2)).sqrt();
    if dist < lids[2].max(lids[6]) * 1.1 {
        *s = CallEyes::default();
        return 0.;
    }
    if s.eyes.is_some()
        && ((center.0 - s.center.0).abs() > s.distance * 0.7
            || (center.1 - s.center.1).abs() > s.distance * 0.9
            || dist / s.distance < 0.65
            || dist / s.distance > 1.5)
    {
        *s = CallEyes::default();
        return 0.;
    }
    let open = (0..2).all(|i| {
        let j = i * 4;
        let r = &lids[j..j + 4];
        let m = &marks[j..j + 4];
        r[3] / r[2] >= 0.32
            && m.iter().all(|v| v.is_finite())
            && m[2] >= 1.5
            && m[3] >= 1.25
            && (m[0] - r[0]).abs() < r[2] * 0.35
            && (m[1] - r[1]).abs() < r[3] * 0.4
            && m[2] < r[2] * 0.4
            && m[3] < r[3] * 0.6
    });
    // Compare patches below the eyes, so a lid covering the pupil isn't a lighting change.
    let light = || {
        let mut total = 0.;
        for r in lids.as_chunks::<4>().0 {
            for offset in [-0.2, 0., 0.2] {
                let x = ((r[0] + r[2] * offset).round() as usize).min(width as usize - 1);
                let y = ((r[1] + r[2] * 0.64).round() as usize).min(height as usize - 1);
                let idx = y * stride as usize + x * 4;
                total += pixels[idx] as f32 + pixels[idx + 1] as f32 + pixels[idx + 2] as f32;
            }
        }
        total / 18.
    };
    if open {
        s.light = light();
        s.eyes = Some([
            capture(pixels, stride as usize, &lids[..4], &marks[..4]),
            capture(pixels, stride as usize, &lids[4..], &marks[4..8]),
        ]);
        s.nod = 0.;
        s.captured = seconds;
        s.center = center;
        s.distance = dist;
        s.pose = pose;
        s.angle = (lids[5] - lids[1]).atan2(lids[4] - lids[0]);
        s.blink = false;
        return 0.;
    }
    let Some(eyes) = s.eyes.as_ref() else {
        return 0.;
    };
    let age = seconds - s.captured;
    if age >= 2. {
        s.eyes = None;
        s.blink = false;
        return 0.;
    }
    // Follow the nod as it happens. A fixed delay would reopen the eyes halfway
    // through the movement. A blink that began at rest cannot trigger restoration.
    let angle = (lids[5] - lids[1]).atan2(lids[4] - lids[0]);
    let drop = if let (Some(now), Some(was)) = (pose, s.pose) {
        let relative = (now[1] - center.1) / now[2] - (was[1] - s.center.1) / was[2];
        // Translation of the whole face leaves nose-to-eye geometry unchanged.
        // Nose projection shortens during a forward nod. Require matching downward motion.
        let downward = ((center.1 - s.center.1) / s.distance).max(0.);
        (-relative * 6.0)
            .min(downward)
            .max((now[4] - was[4]).abs() * 0.65)
    } else {
        (center.1 - s.center.1) / s.distance
    };
    let aperture = (lids[3] / eyes[0].rect[3]).max(lids[7] / eyes[1].rect[3]);
    // During a confirmed nod, don't classify a single noisy landmark as a new blink.
    // Release the envelope as the face returns to the original height.
    let drop = if pose.is_some() {
        let downward = ((center.1 - s.center.1) / s.distance).max(0.);
        s.nod = drop.max((s.nod * 0.94).min(downward));
        s.nod
    } else {
        drop
    };
    if aperture < 0.54 && drop < 0.085 {
        s.blink = true;
    }
    if s.blink {
        return 0.;
    }
    let smooth = |x: f32| {
        let x = x.clamp(0., 1.);
        x * x * (3. - 2. * x)
    };
    let pose_quality = if let (Some(now), Some(was)) = (pose, s.pose) {
        let scale = (now[2] / was[2]).ln().abs();
        (1. - ((now[3] - was[3]).abs() / 0.65).min(1.))
            * (1. - (scale / 0.45).min(1.))
            * (1. - ((angle - s.angle).abs() / 0.8).min(1.))
    } else {
        1.
    };
    let light_quality = if pose.is_some() {
        1. - ((light() - s.light).abs() / 100.).min(1.)
    } else {
        1.
    };
    let k = pose_quality
        * light_quality
        * smooth((drop - 0.035) / 0.18)
        * smooth((0.91 - aperture) / 0.35)
        * smooth(((2. - age) / 0.35) as f32)
        * strength(amount) as f32;
    if k <= 0. {
        return 0.;
    }
    let (sn, cs) = (angle - s.angle).sin_cos();
    for (i, e) in eyes.iter().enumerate() {
        let j = i * 4;
        let cx = lids[j];
        let cy = lids[j + 1] - 0.16 * e.rect[3] * k;
        let w = lids[j + 2];
        let h = (e.rect[3] * w / e.rect[2]).max(lids[j + 3]);
        let x0 = (cx - w * 0.5).floor().max(0.) as usize;
        let x1 = (cx + w * 0.5).ceil().min(width as f32 - 1.) as usize;
        let y0 = (cy - h * 0.88).floor().max(0.) as usize;
        let y1 = (cy + h * 0.88).ceil().min(height as f32 - 1.) as usize;
        for y in y0..=y1 {
            for x in x0..=x1 {
                let dx = (x as f32 - cx) * 2. / w;
                let dy = (y as f32 - cy) * 2. / h;
                let blend = ((1. - dx * dx - dy * dy * 0.34) * 3.).clamp(0., 1.) * k;
                if blend <= 0. {
                    continue;
                }

                let rx = cs * dx * w * 0.5 + sn * dy * h * 0.5;
                let ry = -sn * dx * w * 0.5 + cs * dy * h * 0.5;
                let sx = (e.rect[0] + rx * e.rect[2] / w - e.x as f32)
                    .round()
                    .clamp(0., (e.w - 1) as f32) as usize;
                let sy = (e.rect[1] + ry * e.rect[3] / h - e.y as f32)
                    .round()
                    .clamp(0., (e.h - 1) as f32) as usize;
                let src = (sy * e.w + sx) * 4;
                let dst = y * stride as usize + x * 4;
                for c in 0..3 {
                    pixels[dst + c] = (pixels[dst + c] as f32 * (1. - blend)
                        + e.pixels[src + c] as f32 * blend)
                        .round() as u8;
                }
            }
        }
        lids[j + 1] = cy;
        lids[j + 3] += (h - lids[j + 3]) * k;
        marks[j] = cx + (e.mark[0] - e.rect[0]) * w / e.rect[2];
        marks[j + 1] = cy + (e.mark[1] - e.rect[1]) * h / e.rect[3];
        marks[j + 2] = e.mark[2] * w / e.rect[2];
        marks[j + 3] = e.mark[3] * h / e.rect[3];
    }
    k
}

// Looking at a stationary screen as the head descends requires counter-rotation.
#[no_mangle]
pub extern "C" fn vc_call_elevation(elevation: f32, restored: f32) -> f32 {
    (elevation + 0.08 * strength(restored) as f32).min(0.25)
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn blink_downward_hold_and_timeout() {
        let mut state = CallEyes::default();
        let mut frame = vec![100; 160 * 100 * 4];
        let mut marks = [45., 35., 4., 3., 115., 35., 4., 3., 0., 0., 0., 0.];
        let mut lids = [45., 35., 30., 12., 115., 35., 30., 12.];
        let mut run = |t, marks: &mut [f32; 12], lids: &mut [f32; 8]| unsafe {
            vc_call_eyes(
                &mut state,
                frame.as_mut_ptr(),
                160,
                100,
                640,
                t,
                marks.as_mut_ptr(),
                lids.as_mut_ptr(),
                1.,
            )
        };
        assert_eq!(run(0., &mut marks, &mut lids), 0.);
        lids[3] = 4.;
        lids[7] = 4.;
        marks[..8].fill(0.);
        // Eyelid centers alone can move several pixels during an ordinary blink.
        lids[1] = 40.;
        lids[5] = 40.;
        assert_eq!(run(0.1, &mut marks, &mut lids), 0.);
        assert_eq!(run(0.34, &mut marks, &mut lids), 0.); // blink with slight lid movement
        lids[1] = 50.;
        lids[5] = 50.;
        assert_eq!(run(0.45, &mut marks, &mut lids), 0.); // a prior blink cannot trigger restoration
        assert_eq!(run(0.60, &mut marks, &mut lids), 0.);
        assert_eq!(run(0.80, &mut marks, &mut lids), 0.);
        // Reopen at rest, then look down. A shallow nod blends only partially.
        marks[..8].copy_from_slice(&[45., 35., 4., 3., 115., 35., 4., 3.]);
        lids = [45., 35., 30., 12., 115., 35., 30., 12.];
        assert_eq!(run(0.84, &mut marks, &mut lids), 0.);
        let down = [45., 43., 30., 4., 115., 43., 30., 4.];
        lids = down;
        marks[..8].fill(0.);
        let partial = run(0.88, &mut marks, &mut lids);
        assert!(partial > 0. && partial < 1.);
        lids = [45., 54., 30., 4., 115., 54., 30., 4.];
        assert_eq!(run(0.92, &mut marks, &mut lids), 1.);
        assert!(marks[2] > 0. && lids[3] > 4.);
        for n in 10..=28 {
            lids = [45., 54., 30., 4., 115., 54., 30., 4.];
            run(n as f64 * 0.1, &mut marks, &mut lids);
        }
        assert_eq!(run(2.9, &mut marks, &mut lids), 0.);
    }
    #[test]
    fn pose_rejects_translation_and_attenuates_turn_and_lighting() {
        fn run(pose: [f32; 5], eye_y: f32, light: u8) -> f32 {
            let mut state = CallEyes::default();
            let mut frame = vec![100; 160 * 100 * 4];
            let mut marks = [45., 35., 4., 3., 115., 35., 4., 3., 0., 0., 0., 0.];
            let mut lids = [45., 35., 30., 12., 115., 35., 30., 12.];
            let base = [80., 60., 120., 0., 0.];
            unsafe {
                vc_call_eyes_pose(
                    &mut state,
                    frame.as_mut_ptr(),
                    160,
                    100,
                    640,
                    0.,
                    marks.as_mut_ptr(),
                    lids.as_mut_ptr(),
                    1.,
                    base.as_ptr(),
                );
            }
            frame.fill(light);
            marks[..8].fill(0.);
            lids = [45., eye_y, 30., 5., 115., eye_y, 30., 5.];
            unsafe {
                vc_call_eyes_pose(
                    &mut state,
                    frame.as_mut_ptr(),
                    160,
                    100,
                    640,
                    0.1,
                    marks.as_mut_ptr(),
                    lids.as_mut_ptr(),
                    1.,
                    pose.as_ptr(),
                )
            }
        }
        assert_eq!(
            run([80., 70., 120., 0., 0.], 45., 100),
            0.,
            "translation is not a nod"
        );
        let nod = run([80., 68., 120., 0., 0.25], 40., 100);
        assert!(nod > 0.);
        assert!(run([80., 68., 120., 0.5, 0.25], 40., 100) < nod);
        assert!(run([80., 68., 120., 0., 0.25], 40., 180) < nod);
    }
    #[test]
    fn pitch_compensation_follows_restore_weight() {
        assert_eq!(vc_call_elevation(0.085, 0.), 0.085);
        assert!((vc_call_elevation(0.085, 1.) - 0.165).abs() < 1e-6);
        assert_eq!(vc_call_elevation(0.21, 1.), 0.25);
    }
    #[test]
    fn invalid_geometry_and_frame_are_safe() {
        let mut state = CallEyes::default();
        let mut frame = vec![0; 8 * 8 * 4];
        let mut marks = [0.; 12];
        let mut lids = [0.; 8];
        lids[..4].copy_from_slice(&[7., 7., 10., 10.]);
        assert_eq!(
            unsafe {
                vc_call_eyes(
                    &mut state,
                    frame.as_mut_ptr(),
                    8,
                    8,
                    32,
                    0.,
                    marks.as_mut_ptr(),
                    lids.as_mut_ptr(),
                    1.,
                )
            },
            0.
        );
        assert_eq!(
            unsafe {
                vc_call_eyes(
                    &mut state,
                    frame.as_mut_ptr(),
                    8,
                    8,
                    1,
                    0.,
                    marks.as_mut_ptr(),
                    lids.as_mut_ptr(),
                    1.,
                )
            },
            0.
        );
    }
}
