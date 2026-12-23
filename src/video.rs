use crate::{frame_len, rand, strength, tap, SLOT};
use std::f64::consts::PI;

const TEXT: &[u8] = b"LOREM IPSUM DOLOR SIT AMET   ";
fn glyph(b: u8) -> [u8; 5] {
    match b {
        b'L' => [4, 4, 4, 4, 7],
        b'O' => [7, 5, 5, 5, 7],
        b'R' => [6, 5, 6, 5, 5],
        b'E' => [7, 4, 6, 4, 7],
        b'M' => [5, 7, 7, 5, 5],
        b'I' => [7, 2, 2, 2, 7],
        b'P' => [6, 5, 6, 4, 4],
        b'S' => [7, 4, 7, 1, 7],
        b'U' => [5, 5, 5, 5, 7],
        b'D' => [6, 5, 5, 5, 6],
        b'T' => [7, 2, 2, 2, 2],
        b'A' => [2, 5, 7, 5, 5],
        _ => [0; 5],
    }
}
pub(crate) fn ink(x: usize, y: usize) -> bool {
    y < 5 && x % 4 < 3 && (glyph(TEXT[x / 4 % TEXT.len()])[y] & (4 >> (x % 4))) != 0
}
struct Frame<'a> {
    data: &'a mut [u8],
    w: usize,
    h: usize,
    stride: usize,
}
struct Person<'a> {
    data: &'a [u8],
    w: usize,
    h: usize,
    stride: usize,
    age: f64,
}
impl Frame<'_> {
    fn eye(
        &mut self,
        mark: &[f32],
        epoch: usize,
        level: f64,
        mask: Option<(&[u8], usize, usize, f64)>,
    ) {
        let (x, y, rx, ry) = (
            mark[0] as f64,
            mark[1] as f64,
            mark[2] as f64,
            mark[3] as f64,
        );
        if !mark.iter().all(|n| n.is_finite())
            || rx < 1.5
            || ry < 1.25
            || !(0.0..self.w as f64).contains(&x)
            || !(0.0..self.h as f64).contains(&y)
        {
            return;
        }
        // On small irises a few glyph strokes fit. Close-ups reveal whole words.
        let scale = (rx / 16.).max(1.);
        for py in (y - ry).max(0.) as usize..=((y + ry) as usize).min(self.h - 1) {
            for px in (x - rx).max(0.) as usize..=((x + rx) as usize).min(self.w - 1) {
                let dx = (px as f64 - x) / rx;
                let dy = (py as f64 - y) / ry;
                let r = dx * dx + dy * dy;
                if r >= 0.94 {
                    continue;
                }
                let u = (dx + 0.85) * rx / scale;
                let v = (dy + 0.45 + dx * dx * 0.15) * ry / scale;
                let coverage = match mask {
                    None => {
                        if u >= 0. && v >= 0. && ink(u as usize + epoch * 4, v as usize) {
                            1.
                        } else {
                            0.
                        }
                    }
                    Some((data, w, h, offset)) if w > 0 && h > 0 => {
                        let scale = (ry * 0.9) / h as f64;
                        let tx = ((px as f64 - x) / scale + offset).floor() as i64;
                        let ty = ((py as f64 - y) / scale + h as f64 * 0.5).floor() as i64;
                        if ty >= 0 && ty < h as i64 {
                            data[ty as usize * w + tx.rem_euclid(w as i64) as usize] as f64 / 255.
                        } else {
                            0.
                        }
                    }
                    Some(_) => 0.,
                };
                let glint = (dx + 0.35).powi(2) + (dy + 0.37).powi(2) < 0.036;
                let intensity = level * ((0.94 - r) * 3.).min(1.);
                let light = if glint { 0.46 } else { 0.28 * coverage };
                let shade = if glint { 0. } else { 0.09 * (1. - coverage) };
                let index = py * self.stride + px * 4;
                for (c, (bright, dark)) in [255., 244., 211.]
                    .into_iter()
                    .zip([61., 43., 30.])
                    .enumerate()
                {
                    let p = &mut self.data[index + c];
                    let v = *p as f64;
                    *p =
                        (v + intensity * ((bright - v) * light + (dark - v) * shade)).round() as u8;
                }
            }
        }
    }

    fn shoulder(&mut self, point: &[f32], amount: f64, person: Option<&Person>) {
        let (x, y) = (point[0] as f64, point[1] as f64);
        if amount.abs() < 0.006
            || x <= 0.
            || y <= 0.
            || !x.is_finite()
            || !y.is_finite()
            || x >= self.w as f64
            || y >= self.h as f64
        {
            return;
        }
        let r = (self.h.min(self.w) as f64 * 0.135).max(2.);
        let y0 = (y - r).max(0.) as usize;
        let y1 = ((y + r) as usize).min(self.h - 1);
        let x0 = (x - r * 1.35).max(0.) as usize;
        let x1 = ((x + r * 1.35) as usize).min(self.w - 1);
        // Scan towards the source rows, so bilinear resampling needs no copy.
        for j in y0..=y1 {
            let py = if amount > 0. { y1 - (j - y0) } else { j };
            let dy = (py as f64 - y) / r;
            for px in x0..=x1 {
                let dx = (px as f64 - x) / (r * 1.35);
                let weight = 1. - dx * dx - dy * dy;
                if weight <= 0. {
                    continue;
                }
                let mut shift = amount * weight * weight;
                if let Some(p) = person {
                    let col = px * p.w / self.w;
                    let at = |row: usize| p.data[row * p.h / self.h * p.stride + col];
                    let far = if shift > 0. {
                        py.saturating_sub(shift.ceil() as usize)
                    } else {
                        (py + (-shift).ceil() as usize).min(self.h - 1)
                    };
                    let k = ((at(py).min(at(far)) as f64 - 80.) / 140.).clamp(0., 1.);
                    if k == 0. {
                        continue;
                    }
                    shift *= k * k * (3. - 2. * k);
                }
                let src = (py as f64 - shift).clamp(0., (self.h - 1) as f64);
                let pos = py * self.stride + px * 4;
                let lo = src as usize * self.stride + px * 4;
                let hi = ((src as usize + 1).min(self.h - 1)) * self.stride + px * 4;
                let frac = src.fract();
                for c in 0..3 {
                    self.data[pos + c] = (self.data[lo + c] as f64 * (1. - frac)
                        + self.data[hi + c] as f64 * frac)
                        .round() as u8;
                }
            }
        }
    }
}

/// Transforms the specified regions of a top-left-origin BGRA frame in place.
///
/// # Safety
/// `bgra` is an exclusive initialized buffer of `stride * height` bytes.
/// `marks` is a separate, readable array of 12 floats laid out as in veilcast.h.
#[allow(clippy::too_many_arguments)]
unsafe fn video_impl(
    bgra: *mut u8,
    width: u32,
    height: u32,
    stride: u32,
    seconds: f64,
    seed: u64,
    marks: *const f32,
    eyes: f32,
    shoulders: f32,
    person: Option<Person>,
    mask: Option<(&[u8], usize, usize, f64)>,
) {
    let (e, a) = (strength(eyes), strength(shoulders));
    if bgra.is_null()
        || marks.is_null()
        || !seconds.is_finite()
        || seconds.abs() > 1e10
        || (e == 0. && a == 0.)
    {
        return;
    }
    let Some(len) = frame_len(width, height, stride) else {
        return;
    };
    let mut f = Frame {
        data: unsafe { std::slice::from_raw_parts_mut(bgra, len) },
        w: width as usize,
        h: height as usize,
        stride: stride as usize,
    };
    let m = unsafe { std::slice::from_raw_parts(marks, 12) };
    if a > 0. {
        let slot = (seconds / SLOT).floor() as i64;
        let mut movement = [0.; 2];
        if let Some(p) = person.as_ref().filter(|p| p.age >= 0.) {
            if p.age < 0.21 {
                let side = usize::from(rand(seed, ((seconds - p.age) * 4.).round() as i64) > 0.5);
                let delta = (PI * p.age / 0.21).sin().powi(2);
                movement[side] = -delta;
                movement[1 - side] = 0.28 * delta;
            }
        } else {
            for s in slot - 2..=slot {
                let Some(t) = tap(seed, s) else { continue };
                let d = seconds - t;
                if !(0.0..0.21).contains(&d) {
                    continue;
                }
                let side = usize::from(rand(seed ^ 0x9a, s) > 0.5);
                let offset = (PI * d / 0.21).sin().powi(2) * (0.5 + rand(seed ^ 0x99, s) * 0.5);
                movement[side] -= offset;
                movement[1 - side] += offset * 0.28;
            }
        }
        for (side, delta) in movement.into_iter().enumerate() {
            f.shoulder(
                &m[8 + side * 2..10 + side * 2],
                delta * a * (height as f64 * 0.005).clamp(1.5, 7.),
                person.as_ref(),
            );
        }
    }
    if e > 0. {
        let epoch = ((seconds * 2.6).floor() as i64 + (seed % TEXT.len() as u64) as i64)
            .rem_euclid(TEXT.len() as i64) as usize;
        for eye in m[..8].as_chunks::<4>().0 {
            f.eye(eye, epoch, e, mask);
        }
    }
}

/// Original rendering API.
/// # Safety
/// The frame and marks must point to valid buffers as declared in the header.
#[no_mangle]
pub unsafe extern "C" fn vc_video(
    bgra: *mut u8,
    width: u32,
    height: u32,
    stride: u32,
    seconds: f64,
    seed: u64,
    marks: *const f32,
    eyes: f32,
    shoulders: f32,
) {
    unsafe {
        video_impl(
            bgra, width, height, stride, seconds, seed, marks, eyes, shoulders, None, None,
        )
    }
}

/// Custom text reflection. Alpha is a tightly packed mask, or null for no text.
/// # Safety
/// Frame and marks follow vc_video. A non-null mask must contain text_width * text_height bytes.
#[no_mangle]
pub unsafe extern "C" fn vc_video_text(
    bgra: *mut u8,
    width: u32,
    height: u32,
    stride: u32,
    seconds: f64,
    seed: u64,
    marks: *const f32,
    eyes: f32,
    shoulders: f32,
    alpha: *const u8,
    text_width: u32,
    text_height: u32,
) {
    let w = text_width as usize;
    let h = text_height as usize;
    let mask = if !alpha.is_null() && w > 0 && w <= 8192 && h > 0 && h <= 8192 {
        let len = w * h;
        unsafe { std::slice::from_raw_parts(alpha, len) }
    } else {
        &[]
    };
    let offset = if seconds.is_finite() {
        seconds * 18. + (seed % 97) as f64
    } else {
        0.
    };
    unsafe {
        video_impl(
            bgra,
            width,
            height,
            stride,
            seconds,
            seed,
            marks,
            eyes,
            shoulders,
            None,
            Some((mask, if mask.is_empty() { 0 } else { w }, h, offset)),
        )
    }
}

#[cfg(test)]
mod text_tests {
    use super::*;
    #[test]
    fn mask_alpha_and_padding() {
        let (w, h, stride) = (80, 60, 328);
        let original = vec![80; stride * h];
        let marks = [30., 30., 15., 12., 50., 30., 15., 12., 0., 0., 0., 0.];
        let mask = vec![255; 32 * 24];
        let zero = vec![0; 32 * 24];
        let render = |alpha: *const u8| {
            let mut frame = original.clone();
            unsafe {
                vc_video_text(
                    frame.as_mut_ptr(),
                    w as u32,
                    h as u32,
                    stride as u32,
                    1.,
                    89,
                    marks.as_ptr(),
                    1.,
                    0.,
                    alpha,
                    32,
                    24,
                );
            }
            frame
        };
        let full = render(mask.as_ptr());
        let empty = render(std::ptr::null());
        assert_ne!(full, empty);
        assert_eq!(empty, render(zero.as_ptr()));
        for y in 0..h {
            assert_eq!(
                &full[y * stride + w * 4..(y + 1) * stride],
                &original[y * stride + w * 4..(y + 1) * stride]
            );
        }
        let mut disabled = original.clone();
        unsafe {
            vc_video_text(
                disabled.as_mut_ptr(),
                w as u32,
                h as u32,
                stride as u32,
                1.,
                89,
                marks.as_ptr(),
                0.,
                0.,
                mask.as_ptr(),
                32,
                24,
            );
        }
        assert_eq!(disabled, original);
    }
}

/// # Safety
/// Frame and marks follow vc_video. Mask contains mh rows of mstride bytes.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn vc_shoulders_masked(
    bgra: *mut u8,
    width: u32,
    height: u32,
    stride: u32,
    seconds: f64,
    seed: u64,
    marks: *const f32,
    amount: f32,
    mask: *const u8,
    mw: u32,
    mh: u32,
    mstride: u32,
    age: f64,
) {
    if mask.is_null() || mw == 0 || mh == 0 || mstride < mw || !age.is_finite() {
        return;
    }
    let Some(len) = (mh as usize)
        .checked_mul(mstride as usize)
        .filter(|n| *n <= isize::MAX as usize)
    else {
        return;
    };
    let p = Person {
        data: unsafe { std::slice::from_raw_parts(mask, len) },
        w: mw as usize,
        h: mh as usize,
        stride: mstride as usize,
        age,
    };
    unsafe {
        video_impl(
            bgra,
            width,
            height,
            stride,
            seconds,
            seed,
            marks,
            0.,
            amount,
            Some(p),
            None,
        )
    }
}
#[test]
fn shoulder_preserves_background_and_settles() {
    let base: Vec<u8> = (0..128 * 128 * 4).map(|i| (i / 512 * 2) as u8).collect();
    let mut marks = [0.; 12];
    marks[8..].copy_from_slice(&[60., 60., 70., 60.]);
    let run = |level, age| {
        let mask: Vec<u8> = (0..64 * 65)
            .map(|i| if i % 65 >= 32 { level } else { 0 })
            .collect();
        let mut frame = base.clone();
        unsafe {
            vc_shoulders_masked(
                frame.as_mut_ptr(),
                128,
                128,
                512,
                1.,
                1,
                marks.as_ptr(),
                1.,
                mask.as_ptr(),
                64,
                64,
                65,
                age,
            )
        }
        frame
    };
    let full = run(255, 0.1);
    assert_ne!(base, full);
    for (a, b) in base.chunks(512).zip(full.chunks(512)) {
        assert_eq!(a[..256], b[..256]);
    }
    assert_eq!(base, run(255, 0.3));
    assert_ne!(full, run(140, 0.1));
    assert_eq!(base, run(0, 0.1));
}
