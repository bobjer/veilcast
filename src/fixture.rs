//! Camera-free calibration card. The three marked regions use the live processing path.
use crate::frame_len;

/// # Safety
/// `bgra` and `marks` must be separate, writable arrays of stride * height bytes and
/// 12 floats respectively. BGRA pixels are opaque and padding is left alone.
#[no_mangle]
pub unsafe extern "C" fn vc_fixture(
    bgra: *mut u8,
    width: u32,
    height: u32,
    stride: u32,
    marks: *mut f32,
) {
    let Some(len) = frame_len(width, height, stride) else {
        return;
    };
    if bgra.is_null() || marks.is_null() {
        return;
    }
    let dst = unsafe { std::slice::from_raw_parts_mut(bgra, len) };
    let m = unsafe { std::slice::from_raw_parts_mut(marks, 12) };
    let size = height as f32;
    let cx = width as f32 * 0.5;
    for (i, sign) in [(0, -1.), (1, 1.)] {
        m[i * 4..i * 4 + 4].copy_from_slice(&[
            cx + sign * size * 0.126,
            size * 0.39,
            size * 0.05,
            size * 0.05,
        ]);
        m[8 + i * 2] = cx + sign * size * 0.35;
        m[9 + i * 2] = size * 0.793;
    }
    for (py, row) in dst.chunks_exact_mut(stride as usize).enumerate() {
        let y = py as f32 / size;
        for (px, p) in row[..width as usize * 4]
            .as_chunks_mut::<4>()
            .0
            .iter_mut()
            .enumerate()
        {
            let x = ((px as f32 - cx) / size).abs();
            let oval =
                |u: f32, v: f32, w: f32, h: f32| ((x - u) / w).powi(2) + ((y - v) / h).powi(2);
            let rounded = |u: f32, v: f32, w: f32, h: f32, r: f32| {
                let dx = ((x - u).abs() - w + r).max(0.);
                let dy = ((y - v).abs() - h + r).max(0.);
                dx * dx + dy * dy < r * r
            };
            let mut rgb = [21., 28., 42.];
            let halo = (1. - (x * x + (y - 0.53).powi(2)) * 1.75).max(0.);
            for (c, t) in rgb.iter_mut().zip([12., 41., 43.]) {
                *c += halo * t
            }
            if (x * 16.).fract() < 0.017 || (y * 16.).fract() < 0.017 {
                for c in &mut rgb {
                    *c += 5.;
                }
            }
            let suit = oval(0., 1.15, 0.55, 0.49);
            if suit < 1. {
                rgb = [46., 145., 140.];
                if suit > 0.955 {
                    rgb = [124., 229., 206.]
                }
                if oval(0.375, 0.97, 0.19, 0.205) < 1. {
                    rgb = if ((y + 0.55 * x) * 45.).fract() < 0.27 {
                        [69., 123., 129.]
                    } else {
                        [24., 77., 86.]
                    };
                }
                if x < 0.18 || (y > 0.9 && x < 0.25) {
                    rgb = [21., 60., 70.];
                }
            }
            if rounded(0., 0.675, 0.155, 0.116, 0.042) {
                rgb = [12., 33., 48.]
            }
            if rounded(0.335, 0.392, 0.046, 0.098, 0.038) {
                rgb = [36., 144., 140.]
            }
            if rounded(0., 0.389, 0.34, 0.279, 0.193) {
                let s = 1. - 0.42 * y - 0.32 * x;
                rgb = [204. * s, 238. * s, 230. * s];
                if rounded(0., 0.377, 0.285, 0.173, 0.128) {
                    rgb = [11., 24., 36.];
                }
                if rounded(0., 0.59, 0.044, 0.008, 0.006) {
                    rgb = [26., 71., 76.];
                }
            }
            let r = oval(0.126, 0.39, 0.083, 0.083);
            if r < 1. {
                rgb = [56., 119., 121.]
            }
            if r < 0.84 {
                rgb = [104., 239., 209.]
            }
            if r < 0.48 {
                rgb = [25., 76., 86.]
            }
            if r < 0.35 {
                rgb = [14., 32., 48.]
            }
            if oval(0.105, 0.352, 0.01, 0.01) < 1. {
                rgb = [215., 253., 246.]
            }
            p.copy_from_slice(&[rgb[2] as u8, rgb[1] as u8, rgb[0] as u8, 255]);
        }
    }
}
