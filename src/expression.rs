use crate::{frame_len, strength};

fn bump(x: f32, y: f32, cx: f32, cy: f32, rx: f32, ry: f32) -> f32 {
    let r = ((x - cx) / rx).powi(2) + ((y - cy) / ry).powi(2);
    (1. - r).max(0.).powi(2)
}

/// Applies a localized expression adjustment to an exclusively writable BGRA frame.
/// # Safety
/// The frame contains stride * height bytes and features contains 22 separate floats.
#[no_mangle]
pub unsafe extern "C" fn vc_expression(
    bgra: *mut u8,
    width: u32,
    height: u32,
    stride: u32,
    features: *const f32,
    amount: f32,
) {
    let amount = strength(amount) as f32;
    if bgra.is_null() || features.is_null() || amount == 0. || width < 3 || height < 3 {
        return;
    }
    let Some(len) = frame_len(width, height, stride) else {
        return;
    };
    let f = unsafe { std::slice::from_raw_parts(features, 22) };
    if !f.iter().all(|v| v.is_finite()) {
        return;
    }
    let (w, h) = (width as f32, height as f32);
    let valid = |x: f32, y: f32| x > 0. && y > 0. && x < w - 1. && y < h - 1.;
    if !valid(f[0], f[1])
        || !valid(f[4], f[5])
        || f[4] <= f[0]
        || f[2] <= 2.
        || f[3] < 0.
        || f[6] <= 2.
        || f[7] < 0.
    {
        return;
    }
    let eye_distance = (f[4] - f[0]).hypot(f[5] - f[1]);
    let roll = ((f[5] - f[1]) / (f[4] - f[0])).atan();
    // Keep normal conversational motion in the flat part of the response.
    let frontal = |angle: f32, limit: f32| ((limit - angle.abs()) / (limit - 0.20)).clamp(0., 1.);
    let attitude = frontal(f[20], 0.85) * frontal(f[21], 0.75) * frontal(roll, 0.62);
    if attitude == 0. || eye_distance < 10. {
        return;
    }
    let mouth = valid(f[12], f[13])
        && valid(f[14], f[15])
        && valid(f[16], f[17])
        && f[14] > f[12]
        && f[18] >= 0.;
    let mouth_w = f[14] - f[12];
    let mouth = mouth
        && mouth_w > eye_distance * 0.25
        && mouth_w < eye_distance * 2.
        && f[16] >= f[12]
        && f[16] <= f[14]
        && f[17] > f[1].max(f[5]);
    let pixels = unsafe { std::slice::from_raw_parts_mut(bgra, len) };

    let stride = stride as usize;
    let gain = amount * attitude;
    let x0 = (f[0] - eye_distance * 0.8).floor().max(0.) as usize;
    let x1 = (f[4] + eye_distance * 0.8).ceil().min(w - 2.) as usize;
    let y0 = (f[1].min(f[5]) - eye_distance * 0.7).floor().max(0.) as usize;
    let y1 = if mouth {
        (f[17] + mouth_w * 0.55).ceil().min(h - 2.) as usize
    } else {
        (f[1].max(f[5]) + eye_distance * 0.6).ceil().min(h - 2.) as usize
    };
    if x0 >= x1 || y0 >= y1 {
        return;
    }
    // Normalize each corner separately in head coordinates. A raised corner
    // needs less lift. Preserve articulation, including the central lip seam.
    let mut lift = [0.; 2];
    if mouth {
        let (sin, cos) = roll.sin_cos();
        let speech = 1. - 0.8 * (f[18] / (mouth_w * 0.48)).clamp(0., 1.);
        for (side, i) in [12, 14].into_iter().enumerate() {
            let raised = (f[17] - f[i + 1]) * cos - (f[16] - f[i]) * sin;
            lift[side] = (0.095 * mouth_w - raised).clamp(0., 0.105 * mouth_w) * speech;
        }
    }
    // All source samples are on the current row or below it, so a top-down
    // traversal never reads a modified pixel or needs a full-frame copy.
    for y in y0..=y1 {
        for x in x0..=x1 {
            let (xf, yf) = (x as f32, y as f32);
            let mut dy = 0.;
            if mouth {
                for (side, i) in [12, 14].into_iter().enumerate() {
                    dy += bump(xf, yf, f[i], f[i + 1], mouth_w * 0.37, mouth_w * 0.38) * lift[side];
                }
                // Keep teeth and the central mouth fixed.
                let protect = bump(
                    xf,
                    yf,
                    f[16],
                    f[17],
                    mouth_w * 0.32,
                    (f[18] * 0.8 + mouth_w * 0.08).max(2.),
                );
                dy *= 1. - protect;
                for (side, i) in [0, 4].into_iter().enumerate() {
                    let cy = f[i + 1] + (f[17] - f[i + 1]) * 0.55;
                    dy += bump(xf, yf, f[i], cy, eye_distance * 0.25, eye_distance * 0.17)
                        * lift[side]
                        * 0.24;
                }
            }
            for (eye, brow) in [(0, 8), (4, 10)] {
                if valid(f[brow], f[brow + 1]) && f[brow + 1] < f[eye + 1] {
                    let separation = f[eye + 1] - f[brow + 1];
                    let brow_factor = if f[19] > 0. {
                        (1.2 - f[19] / eye_distance).clamp(0.2, 1.)
                    } else {
                        0.4
                    };
                    dy += bump(
                        xf,
                        yf,
                        f[brow],
                        f[brow + 1],
                        f[eye + 2] * 0.8,
                        separation * 0.65,
                    ) * (0.44 * eye_distance - separation).clamp(0., 0.07 * eye_distance)
                        * 0.5
                        * brow_factor;
                }
            }
            // Exclude both eye boxes so pupils and blinks remain unchanged.
            if [0, 4].iter().any(|&i| {
                (xf - f[i]).abs() <= f[i + 2] * 0.65 && (yf - f[i + 1]).abs() <= f[i + 3] * 0.8
            }) {
                continue;
            }
            let sy = (yf + dy * gain).clamp(0., h - 1.);
            if (sy - yf).abs() < 0.001 {
                continue;
            }
            let iy = (sy.floor() as usize).min(height as usize - 2);
            let frac = sy - iy as f32;
            let dst = y * stride + x * 4;
            let src = iy * stride + x * 4;
            for c in 0..3 {
                pixels[dst + c] = (pixels[src + c] as f32 * (1. - frac)
                    + pixels[src + stride + c] as f32 * frac)
                    .round() as u8;
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn localized_and_disabled() {
        let (w, h, stride) = (120, 100, 488);
        let mut image = vec![0; stride * h];
        for y in 0..h {
            for x in 0..w {
                for c in 0..4 {
                    image[y * stride + x * 4 + c] = ((y * 13 + x * 7 + c) % 256) as u8;
                }
            }
        }
        let original = image.clone();
        let features = [
            35., 30., 16., 8., 85., 30., 16., 8., 35., 20., 85., 20., 43., 68., 77., 68., 60., 70.,
            2., 20., 0., 0.,
        ];
        unsafe {
            vc_expression(
                image.as_mut_ptr(),
                w as u32,
                h as u32,
                stride as u32,
                features.as_ptr(),
                0.,
            );
        }
        assert_eq!(image, original);
        unsafe {
            vc_expression(
                image.as_mut_ptr(),
                w as u32,
                h as u32,
                stride as u32,
                features.as_ptr(),
                1.,
            );
        }
        assert_ne!(image, original);
        for y in 0..h {
            assert_eq!(
                &image[y * stride + w * 4..(y + 1) * stride],
                &original[y * stride + w * 4..(y + 1) * stride]
            );
        }
        for (x, y) in [(0, 0), (35, 30), (85, 30), (60, 70)] {
            assert_eq!(
                &image[y * stride + x * 4..y * stride + x * 4 + 4],
                &original[y * stride + x * 4..y * stride + x * 4 + 4]
            );
        }
        let mut invalid = original.clone();
        let mut f = features;
        f[0] = f32::NAN;
        unsafe {
            vc_expression(
                invalid.as_mut_ptr(),
                w as u32,
                h as u32,
                stride as u32,
                f.as_ptr(),
                1.,
            );
        }
        assert_eq!(invalid, original);
    }
}
