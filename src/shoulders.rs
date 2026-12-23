/// Measure shoulder points from a top-left-origin one-byte person confidence mask.
///
/// # Safety
/// `out` must point to four writable floats. `face`, when non-null, must point to
/// four floats. `mask`, when non-null and dimensions are valid, must address
/// `stride * height` bytes. The buffers must not overlap.
#[no_mangle]
pub unsafe extern "C" fn vc_shoulder_contour(
    mask: *const u8,
    width: u32,
    height: u32,
    stride: u32,
    face: *const f32,
    out: *mut f32,
) -> u32 {
    if out.is_null() {
        return 0;
    }
    let result = unsafe { std::slice::from_raw_parts_mut(out, 4) };
    result.fill(0.);
    let Some(len) = (stride as usize)
        .checked_mul(height as usize)
        .filter(|n| *n <= isize::MAX as usize)
    else {
        return 0;
    };
    if mask.is_null() || face.is_null() || width == 0 || height == 0 || stride < width {
        return 0;
    }
    let f = unsafe { std::slice::from_raw_parts(face, 4) };
    if f.iter().any(|v| !v.is_finite())
        || f[0] < 0.
        || f[1] < 0.
        || f[2] <= 0.
        || f[3] <= 0.
        || f[0] + f[2] > 1.
        || f[1] + f[3] > 1.
    {
        return 0;
    }
    let data = unsafe { std::slice::from_raw_parts(mask, len) };
    let w = width as usize;
    let h = height as usize;
    let fw = f[2] * width as f32;
    let fh = f[3] * height as f32;
    if fw < 8. || fh < 8. {
        return 0;
    }
    let cx = (f[0] + f[2] * 0.5) * width as f32;
    // Keep the centre of the effect below the chin, even when a head tilts
    // down slightly past the top of a shoulder. Reject hair and tall collars.
    let chin = ((f[1] + f[3]) * height as f32).ceil() as usize;
    let sustain = (fh * 0.10).round().max(2.) as usize;
    let start = chin.saturating_sub(sustain / 2).max(1);
    let end = ((f[1] + 2.0 * f[3]) * height as f32)
        .ceil()
        .min((h - 1) as f32) as usize;
    if start >= end || cx < 0. || cx >= w as f32 {
        return 0;
    }
    let pixel = |x: usize, y: usize| data[y * stride as usize + x] >= 128;
    let background = (fh * 0.06).round().max(2.) as usize;
    let inner = (cx.round() as usize).min(w - 1);
    let mut bits = 0;
    for side in 0..2 {
        let sign = if side == 0 { 1. } else { -1. };
        let mut candidates = Vec::with_capacity(9);
        for i in 0..9 {
            let x = cx + sign * fw * (0.78 + 0.62 * i as f32 / 8.);
            if x < 1. || x >= (w - 1) as f32 {
                continue;
            }
            let x = x.round() as usize;
            for y in start..end {
                if y < background || y + sustain >= h || !pixel(x, y) {
                    continue;
                }
                if !(y - background..y).all(|yy| !pixel(x, yy))
                    || !(y..y + sustain).all(|yy| pixel(x, yy))
                {
                    continue;
                }
                let (left, right) = if x < inner { (x, inner) } else { (inner, x) };
                let check_y = (y + sustain / 2).min(h - 1);
                let count = (left..=right).filter(|xx| pixel(*xx, check_y)).count();
                if count * 10 >= (right - left + 1) * 9 {
                    candidates.push((x, check_y));
                }
                break;
            }
        }
        if candidates.len() < 3 {
            continue;
        }
        candidates.sort_by_key(|p| p.1);
        let median = candidates[candidates.len() / 2].1;
        let tolerance = (fh * 0.25).max(3.) as usize;
        candidates.retain(|p| p.1.abs_diff(median) <= tolerance);
        if candidates.len() < 3 {
            continue;
        }
        candidates.sort_by_key(|p| p.0);
        let (x, y) = candidates[candidates.len() / 2];
        result[side * 2] = x as f32 / width as f32;
        result[side * 2 + 1] = y as f32 / height as f32;
        bits |= 1 << side;
    }
    bits
}

#[cfg(test)]
mod tests {
    use super::*;
    const W: usize = 160;
    const H: usize = 120;
    const STRIDE: usize = 168;
    const FACE: [f32; 4] = [0.375, 0.15, 0.25, 0.30];
    fn call(mask: &[u8], face: &[f32; 4], stride: u32) -> (u32, [f32; 4]) {
        let mut out = [9.; 4];
        let bits = unsafe {
            vc_shoulder_contour(
                mask.as_ptr(),
                W as u32,
                H as u32,
                stride,
                face.as_ptr(),
                out.as_mut_ptr(),
            )
        };
        (bits, out)
    }
    fn body() -> Vec<u8> {
        let mut m = vec![0; STRIDE * H];
        for y in 62..H {
            for x in 25..135 {
                m[y * STRIDE + x] = 255;
            }
        }
        m
    }
    #[test]
    fn finds_both_on_padded_mask_and_shifted_face() {
        let (bits, out) = call(&body(), &FACE, STRIDE as u32);
        assert_eq!(bits, 3);
        assert!(out[0] > 0.5 && out[2] < 0.5);
        assert_eq!(out[1], 64. / H as f32);
        let mut m = vec![0; STRIDE * H];
        for y in 62..H {
            for x in 45..155 {
                m[y * STRIDE + x] = 255;
            }
        }
        let (bits, _) = call(&m, &[0.5, 0.15, 0.25, 0.30], STRIDE as u32);
        assert_eq!(bits, 3);
    }
    #[test]
    fn missing_or_invalid_masks_return_zeros() {
        for m in [vec![0; STRIDE * H], vec![255; STRIDE * H]] {
            assert_eq!(call(&m, &FACE, STRIDE as u32), (0, [0.; 4]));
        }
        assert_eq!(call(&body(), &FACE, 1), (0, [0.; 4]));
        assert_eq!(
            call(&body(), &[f32::NAN, 0., 0.2, 0.2], STRIDE as u32),
            (0, [0.; 4])
        );
        let mut out = [1.; 4];
        assert_eq!(
            unsafe {
                vc_shoulder_contour(
                    body().as_ptr(),
                    W as u32,
                    H as u32,
                    STRIDE as u32,
                    std::ptr::null(),
                    out.as_mut_ptr(),
                )
            },
            0
        );
        assert_eq!(out, [0.; 4]);
    }
    #[test]
    fn chin_at_top_edge_still_places_effect_inside_shoulder() {
        let mut m = body();
        for y in 53..62 {
            m[y * STRIDE + 25..y * STRIDE + 135].fill(255);
        }
        let (bits, out) = call(&m, &FACE, STRIDE as u32);
        assert_eq!(bits, 3);
        assert_eq!(out[1], 55. / H as f32);
        assert_eq!(out[3], out[1]);
    }
    #[test]
    fn raised_outline_at_cheek_height_is_not_a_shoulder() {
        let mut m = body();
        for y in 48..62 {
            m[y * STRIDE + 25..y * STRIDE + 135].fill(255);
        }
        assert_eq!(call(&m, &FACE, STRIDE as u32), (0, [0.; 4]));
    }
    #[test]
    fn one_side_and_disconnected_clutter() {
        let mut m = body();
        for y in 0..H {
            for x in 0..80 {
                m[y * STRIDE + x] = 0;
            }
        }
        let (bits, out) = call(&m, &FACE, STRIDE as u32);
        assert_eq!(bits, 1);
        assert_eq!(&out[2..], &[0., 0.]);
        let mut clutter = vec![0; STRIDE * H];
        for y in 62..H {
            for x in 115..140 {
                clutter[y * STRIDE + x] = 255;
            }
        }
        assert_eq!(call(&clutter, &FACE, STRIDE as u32), (0, [0.; 4]));
    }
}
