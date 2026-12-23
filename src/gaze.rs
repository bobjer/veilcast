use crate::{frame_len, rand, strength};

// Jitter a 90 s grid by ±15 s. Adjacent differences are always 60..120 s
// regardless of frame drops or paused capture. No scheduling thread or timers.
fn at(seed: u64, i: i64) -> f64 {
    90. * i as f64 + rand(seed ^ 0xefe4, i) * 30. - 15.
}
#[no_mangle]
pub extern "C" fn vc_first_glance(seed: u64) -> f64 {
    at(seed, 1)
}
fn target(seed: u64, t: f64, height: f32) -> (f32, f32) {
    let i = (t / 90.).round() as i64;
    let normal = (0., -height.clamp(-0.25, 0.25));
    if i < 1 {
        return normal;
    }
    let dt = t - at(seed, i);
    let length = 0.65 + rand(seed ^ 255, i) * 0.95;
    if !(0.0..length).contains(&dt) {
        return normal;
    }
    let k = (dt / 0.11).min((length - dt) / 0.16).clamp(0., 1.);
    let k = (k * k * (3. - 2. * k)) as f32;
    let direction = if rand(seed ^ 187, i) < 0.5 { -1. } else { 1. };
    let x = direction * (0.085 + 0.075 * rand(seed ^ 834, i) as f32);
    let y = 0.03 + 0.135 * rand(seed ^ 499, i) as f32;
    (k * x, normal.1 + (y - normal.1) * k)
}

fn mode_target(seed: u64, t: f64, height: f32, mode: u32) -> (f32, f32) {
    let base = -height.clamp(-0.25, 0.25);
    match mode {
        1 => target(seed, t, height),
        2 => (0., base),
        3 => {
            // Keep the virtual face near the middle of the screen. The vertical
            // offset separates it from the lens even when fixation moves inward.
            let side = if rand(seed ^ 0x617, 0) < 0.5 { -1. } else { 1. };
            let preferred = (side * 0.065, base + 0.265);
            // Independent intervals within minute blocks keep seeking bounded.
            let block = (t / 60.).floor() as i64;
            let local = t.rem_euclid(60.);
            let mut start = 0.4 + rand(seed ^ 0x819, block) * 0.15;
            let mut result = preferred;
            for i in 0..70 {
                let slot = block * 70 + i;
                if i > 0 {
                    let jitter = rand(seed ^ 0x918, slot);
                    start += if block == 0 && i == 1 {
                        1.1 + 0.12 * jitter
                    } else if block == 0 && i == 2 {
                        1.0 + 0.28 * jitter
                    } else {
                        0.87 + 0.67 * jitter
                    };
                }
                if start > local || start > 59.2 {
                    break;
                }
                let elapsed = local - start;
                let transition = 0.24;
                let hold = 0.12 + rand(seed ^ 0x932, slot) * 0.18;
                let weight = (elapsed / transition)
                    .min((2. * transition + hold - elapsed) / transition)
                    .clamp(0., 1.);
                let weight = (weight * weight * (3. - 2. * weight)) as f32;
                if weight == 0. {
                    continue;
                }
                let other = if rand(seed ^ 0x743, slot) < 0.5 {
                    (side * 0.13, preferred.1 - 0.065)
                } else {
                    (side * 0.005, preferred.1 + 0.08)
                };
                result = (
                    preferred.0 + (other.0 - preferred.0) * weight,
                    (preferred.1 + (other.1 - preferred.1) * weight).clamp(-0.3, 0.3),
                );
                break;
            }
            result
        }
        4 => {
            // A line consists of five fixations and one fast return. Start
            // already looking at the left margin, including at session time zero.
            let step = 0.36 + 0.08 * rand(seed ^ 0x321, 0);
            let phase = t.max(0.) / step;
            let i = phase.floor() as i64;
            let f = phase.fract();
            let position = |n: i64| {
                let col = n.rem_euclid(5);
                let row = n.div_euclid(5);
                let x = -0.18 + col as f32 * 0.09 + (rand(seed ^ 0x726, row) as f32 - 0.5) * 0.015;
                let y = base + 0.085 + 0.07 + (row.rem_euclid(3) as f32 - 1.) * 0.025;
                (x, y.clamp(-0.3, 0.3))
            };
            let a = position(i);
            let b = position(i.saturating_add(1));
            let k = ((f - 0.82) / 0.18).clamp(0., 1.) as f32;
            let k = k * k * (3. - 2. * k);
            (a.0 + (b.0 - a.0) * k, a.1 + (b.1 - a.1) * k)
        }
        _ => (0., 0.),
    }
}

// Piecewise linear inverse map: keep the lid edges pinned and sample the old
// pupil at the requested new center. Preserve the person's own iris texture.
fn remap(q: f32, from: f32, to: f32) -> f32 {
    q + (from - to)
        * if q < to {
            (q + 1.) / (to + 1.)
        } else {
            (1. - q) / (1. - to)
        }
}

/// Move both pupils toward a shared optical target. Call before vc_video.
///
/// # Safety
/// The BGRA frame is exclusively writable for stride * height bytes. `marks` is a
/// separate, mutable array of 12 floats, `lids` contains two (cx,cy,width,height) boxes.
/// Pass fresh marks each frame. The function updates their centers for the reflection pass.
#[no_mangle]
pub unsafe extern "C" fn vc_gaze_mode(
    bgra: *mut u8,
    width: u32,
    height: u32,
    stride: u32,
    seconds: f64,
    seed: u64,
    marks: *mut f32,
    lids: *const f32,
    amount: f32,
    elevation: f32,
    mode: u32,
) {
    let amount = strength(amount) as f32;
    if !(1..=4).contains(&mode)
        || bgra.is_null()
        || marks.is_null()
        || lids.is_null()
        || !seconds.is_finite()
        || !elevation.is_finite()
        || amount == 0.
        || width < 3
        || height < 3
    {
        return;
    }
    let Some(len) = frame_len(width, height, stride) else {
        return;
    };
    let pixels = unsafe { std::slice::from_raw_parts_mut(bgra, len) };
    let marks = unsafe { std::slice::from_raw_parts_mut(marks, 12) };
    let lids = unsafe { std::slice::from_raw_parts(lids, 8) };
    let aim = mode_target(seed, seconds, elevation, mode);
    let step = stride as usize;
    for i in [0, 4] {
        let eye = &mut marks[i..i + 4];
        let rect = &lids[i..i + 4];
        if !eye.iter().chain(rect).all(|n| n.is_finite()) || eye[2] < 1.5 || eye[3] < 1.25 {
            continue;
        }
        let (cx, cy, w, h) = (rect[0], rect[1], rect[2], rect[3]);
        if w < 8.
            || h < 3.
            || h < w * 0.095
            || cx < w * 0.5
            || cy < h * 0.5
            || cx + w * 0.5 >= (width - 1) as f32
            || cy + h * 0.5 >= (height - 1) as f32
        {
            continue;
        }
        let from = ((eye[0] - cx) * 2. / w, (eye[1] - cy) * 2. / h);
        if from.0.abs() > 0.91 || from.1.abs() > 0.91 {
            continue;
        }
        let to = (
            from.0 + (2. * aim.0 - from.0) * amount,
            from.1 + (2. * aim.1 - from.1) * amount,
        );
        let x0 = (cx - w * 0.5).floor() as usize;
        let y0 = (cy - h * 0.5).floor() as usize;
        let x1 = (cx + w * 0.5).ceil() as usize;
        let y1 = (cy + h * 0.5).ceil() as usize;
        let bytes = (x1 - x0 + 1) * 4;
        let mut original = Vec::with_capacity(bytes * (y1 - y0 + 1));
        for row in y0..=y1 {
            let j = row * step + x0 * 4;
            original.extend_from_slice(&pixels[j..j + bytes]);
        }
        for y in y0..y1 {
            let dy = (y as f32 - cy) * 2. / h;
            for x in x0..x1 {
                let dx = (x as f32 - cx) * 2. / w;
                let k = ((1. - dx * dx - dy * dy) * 3.).clamp(0., 1.);
                if k <= 0. {
                    continue;
                }
                let sx = (x as f32 + (remap(dx, from.0, to.0) - dx) * w * 0.5 * k)
                    .clamp(x0 as f32, x1 as f32);
                let sy = (y as f32 + (remap(dy, from.1, to.1) - dy) * h * 0.5 * k)
                    .clamp(y0 as f32, y1 as f32);
                let (a, b) = ((sx as usize).min(x1 - 1), (sy as usize).min(y1 - 1));
                let (fx, fy) = (sx - a as f32, sy - b as f32);
                let p = (b - y0) * bytes + (a - x0) * 4;
                for c in 0..3 {
                    let row = |j: usize| {
                        original[j + c] as f32 * (1. - fx) + original[j + c + 4] as f32 * fx
                    };
                    pixels[y * step + x * 4 + c] =
                        (row(p) * (1. - fy) + row(p + bytes) * fy).round() as u8;
                }
            }
        }
        eye[0] = cx + to.0 * w * 0.5;
        eye[1] = cy + to.1 * h * 0.5;
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn glance_intervals_and_return() {
        for seed in 0..64 {
            let mut last = 0.;
            for i in 1..=100 {
                let t = at(seed, i);
                assert!((60.0..=120.0).contains(&(t - last)));
                assert_eq!(target(seed, t - 0.1, 0.1), (0., -0.1));
                assert!(target(seed, t + 0.25, 0.1).0.abs() > 0.08);
                assert_eq!(target(seed, t + 1.61, 0.1), (0., -0.1));
                last = t;
            }
        }
    }
    #[test]
    fn different_source_pupils_point_to_same_camera() {
        let mut m = [21., 22., 4., 4., 82., 18., 4., 4., 0., 0., 0., 0.];
        let lids = [25., 20., 30., 14., 75., 20., 30., 14.];
        let mut img = vec![182; 400 * 40];
        for j in [22 * 400 + 21 * 4, 18 * 400 + 82 * 4] {
            img[j] = 0;
        }
        unsafe {
            vc_gaze(
                img.as_mut_ptr(),
                100,
                40,
                400,
                0.,
                4,
                m.as_mut_ptr(),
                lids.as_ptr(),
                1.,
                1. / 14.,
            );
        }
        for j in [19 * 400 + 25 * 4, 19 * 400 + 75 * 4] {
            assert!(img[j] < 3);
        }
        assert_eq!([m[0], m[1], m[4], m[5]], [25., 19., 75., 19.]);
        assert_eq!(img[0], 182);
    }
}

/// Original camera mode, preserved for existing callers.
/// # Safety
/// Buffers must satisfy the same requirements as vc_gaze_mode.
#[no_mangle]
pub unsafe extern "C" fn vc_gaze(
    bgra: *mut u8,
    width: u32,
    height: u32,
    stride: u32,
    seconds: f64,
    seed: u64,
    marks: *mut f32,
    lids: *const f32,
    amount: f32,
    elevation: f32,
) {
    unsafe {
        vc_gaze_mode(
            bgra, width, height, stride, seconds, seed, marks, lids, amount, elevation, 1,
        )
    }
}

#[cfg(test)]
mod mode_tests {
    use super::*;
    #[test]
    fn targets_and_ranges() {
        let t = vc_first_glance(89) + 0.25;
        assert_ne!(mode_target(89, t, 0.085, 1), mode_target(89, t, 0.085, 2));
        assert_eq!(mode_target(89, t, 0.085, 2), (0., -0.085));
        for mode in [3, 4] {
            let values: Vec<_> = (0..1000)
                .map(|i| mode_target(89, i as f64 / 30., 0.085, mode))
                .collect();
            assert!(values
                .iter()
                .all(|&(x, y)| x.abs() <= 0.2 && y.abs() <= 0.3));
            assert!(values.iter().any(|v| *v != values[0]));
            if mode == 4 {
                assert!(values.iter().any(|v| v.0 < -0.16));
                assert!(values.iter().any(|v| v.0 > 0.16));
            }
        }
    }
    #[test]
    fn call_starts_without_a_jump_and_reading_returns_to_the_margin() {
        assert_eq!(
            mode_target(89, 0., 0.085, 3),
            mode_target(89, 0.35, 0.085, 3)
        );
        let step = 0.36 + 0.08 * rand(89 ^ 0x321, 0);
        let x = |t| mode_target(89, t, 0.085, 4).0;
        assert_eq!(x(0.), x(step * 0.75));
        for i in 0..4 {
            assert!(x(step * (i as f64 + 0.1)) < x(step * (i as f64 + 1.1)));
        }
        assert!(x(step * 4.1) > 0.16 && x(step * 5.1) < -0.16);
    }
    #[test]
    fn call_fixations_are_distinct_smooth_and_height_adjustable() {
        let mut sides = [false; 2];
        for seed in 0..128 {
            let initial = mode_target(seed, 0., 0.085, 3);
            sides[usize::from(initial.0 > 0.)] = true;
            assert!((initial.0.abs() - 0.065).abs() < 1e-6);
            assert!((initial.1 - 0.18).abs() < 1e-6);
            assert_eq!(initial, mode_target(seed, 0.35, 0.085, 3));
            assert!((mode_target(seed, 0., 0.185, 3).1 - (initial.1 - 0.1)).abs() < 1e-6);
            let mut prev = initial;
            let mut first_changes = false;
            let mut later_changes = false;
            for i in 1..=1000 {
                let t = i as f64 / 200.;
                let p = mode_target(seed, t, 0.085, 3);
                assert_eq!(p.0.signum(), initial.0.signum());
                assert!((0.004..=0.131).contains(&p.0.abs()));
                assert!((p.0 - prev.0).abs() < 0.003 && (p.1 - prev.1).abs() < 0.003);
                let direct = mode_target(seed, t, 0.085, 2);
                // Measure both axes: looking below the lens can be horizontally centered.
                assert!(p.1 - direct.1 >= 0.199);
                for eye_height in [10., 14., 18.] {
                    let offset = ((p.0 - direct.0) * 30.).hypot((p.1 - direct.1) * eye_height);
                    assert!(offset > 3.);
                }
                if t < 1.0 && (p.0 - initial.0).abs() > 0.02 {
                    first_changes = true;
                }
                if (2.5..=3.5).contains(&t) && (p.0 - initial.0).abs() > 0.02 {
                    later_changes = true;
                }
                prev = p;
            }
            assert!(first_changes && later_changes);
        }
        assert_eq!(sides, [true, true]);
    }
    #[test]
    fn minute_fixations_have_variable_intervals_and_are_deterministic() {
        let mut times = Vec::new();
        let initial = mode_target(89, 0., 0.085, 3);
        let mut was_active = false;
        for i in 0..6000 {
            let t = i as f64 / 100.;
            let current = mode_target(89, t, 0.085, 3);
            assert_eq!(current, mode_target(89, t, 0.085, 3));
            let active = (current.0 - initial.0).abs() > 0.001;
            if active && !was_active {
                times.push(t);
            }
            was_active = active;
        }
        let intervals: Vec<_> = times.windows(2).map(|v| v[1] - v[0]).collect();
        assert!(intervals.len() > 40);
        let min = intervals.iter().copied().fold(f64::INFINITY, f64::min);
        let max = intervals.iter().copied().fold(0., f64::max);
        assert!(
            max - min > 0.3,
            "fixations should not have one fixed period"
        );
    }
    #[test]
    fn call_transfers_both_pupils_between_face_fixations() {
        let lids = [25., 20., 30., 14., 75., 20., 30., 14.];
        let render = |seed, t, mode| {
            let mut pixels = vec![100; 400 * 40];
            let mut marks = [25., 20., 4., 4., 75., 20., 4., 4., 0., 0., 0., 0.];
            unsafe {
                vc_gaze_mode(
                    pixels.as_mut_ptr(),
                    100,
                    40,
                    400,
                    t,
                    seed,
                    marks.as_mut_ptr(),
                    lids.as_ptr(),
                    1.,
                    0.085,
                    mode,
                );
            }
            marks
        };
        let mut destinations_seen = [false; 2];
        for seed in 0..16 {
            let direct = render(seed, 0., 2);
            let initial = render(seed, 0., 3);
            let side = (initial[0] - direct[0]).signum();
            for eye in [0, 4] {
                let dx = initial[eye] - direct[eye];
                let dy = initial[eye + 1] - direct[eye + 1];
                assert!(dx.hypot(dy) > 4. && dx.abs() < 2.);
                assert!(dy > 3.6);
            }
            let mut transferred = false;
            for frame in 12..=30 {
                let current = render(seed, frame as f64 / 30., 3);
                let farther = side * (current[0] - initial[0]) > 0.;
                let moved_both = [0, 4].iter().all(|&eye| {
                    let dx = side * (current[eye] - initial[eye]);
                    let dy = current[eye + 1] - initial[eye + 1];
                    if farther {
                        dx > 1.8 && dy < -0.8
                    } else {
                        dx < -1.7 && dy > 1.
                    }
                });
                transferred |= moved_both;
                destinations_seen[usize::from(farther)] |= moved_both;
            }
            assert!(
                transferred,
                "seed {seed} did not transfer in the first second"
            );
            assert_eq!(render(seed, 1.49, 3), initial);
        }
        assert_eq!(destinations_seen, [true, true]);
    }
    #[test]
    fn off_legacy_and_blink() {
        let lids = [25., 20., 30., 14., 75., 20., 30., 14.];
        let original = [21., 22., 4., 4., 82., 18., 4., 4., 0., 0., 0., 0.];
        let mut pixels = vec![100; 400 * 40];
        let mut marks = original;
        unsafe {
            vc_gaze_mode(
                pixels.as_mut_ptr(),
                100,
                40,
                400,
                0.,
                89,
                marks.as_mut_ptr(),
                lids.as_ptr(),
                1.,
                0.085,
                0,
            );
        }
        assert_eq!(marks, original);
        assert!(pixels.iter().all(|&p| p == 100));
        let mut a = pixels.clone();
        let mut b = pixels.clone();
        let mut ma = original;
        let mut mb = original;
        let t = vc_first_glance(89) + 0.25;
        unsafe {
            vc_gaze(
                a.as_mut_ptr(),
                100,
                40,
                400,
                t,
                89,
                ma.as_mut_ptr(),
                lids.as_ptr(),
                1.,
                0.085,
            );
            vc_gaze_mode(
                b.as_mut_ptr(),
                100,
                40,
                400,
                t,
                89,
                mb.as_mut_ptr(),
                lids.as_ptr(),
                1.,
                0.085,
                1,
            );
        }
        assert_eq!(a, b);
        assert_eq!(ma, mb);
        let closed = [25., 20., 30., 2., 75., 20., 30., 2.];
        let mut blink = original;
        let mut frame = pixels.clone();
        unsafe {
            vc_gaze_mode(
                frame.as_mut_ptr(),
                100,
                40,
                400,
                0.,
                89,
                blink.as_mut_ptr(),
                closed.as_ptr(),
                1.,
                0.085,
                4,
            );
        }
        assert_eq!(blink, original);
        assert_eq!(frame, pixels);
    }
}
