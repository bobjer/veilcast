/// Smooth detector jitter without retaining a stale face. Each measured eye consists of
/// pupil x,y and full eyelid width,height. Shoulders are points. All units are pixels.
///
/// # Safety
/// `state` and `detections` must be non-overlapping 12-float buffers, the first exclusive.
/// Initialize state with zeros at session start and after a resolution change.
#[no_mangle]
pub unsafe extern "C" fn vc_track(state: *mut f32, detections: *const f32, dt: f32) {
    if state.is_null() || detections.is_null() {
        return;
    }
    let current = unsafe { std::slice::from_raw_parts_mut(state, 12) };
    let raw = unsafe { std::slice::from_raw_parts(detections, 12) };
    for (i, n) in [(0, 4), (4, 4), (8, 2), (10, 2)] {
        let region = &mut current[i..i + n];
        let sample = &raw[i..i + n];
        if sample.iter().any(|v| !v.is_finite() || *v <= 0.)
            || (n == 4 && sample[3] < sample[2] * 0.095)
        {
            region.fill(0.);
            continue;
        }
        let mut target = [0.; 4];
        target[..n].copy_from_slice(sample);
        if n == 4 {
            target[2] = sample[2] * 0.193;
            target[3] = target[2].min(sample[3] * 0.445);
        }
        let lag = if n == 4 { 0.018 } else { 0.092 };
        let jump = if n == 4 { target[2] } else { 65. };
        let alpha = if region[0] == 0.
            || !dt.is_finite()
            || dt <= 0.
            || (region[0] - target[0]).hypot(region[1] - target[1]) > jump
        {
            1.
        } else {
            1. - (-dt / lag).exp()
        };
        for (v, a) in region.iter_mut().zip(target) {
            *v += alpha * (a - *v);
        }
    }
}
