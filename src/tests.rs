use super::*;

#[test]
fn audio_chunks_match_through_active_taps() {
    let mut a = vec![0.; 96000 * 2];
    let mut b = a.clone();
    unsafe {
        vc_audio(a.as_mut_ptr(), 96000, 2, 48000, 1., 42, 0.8);
    }
    for (i, slice) in b.chunks_mut(874).enumerate() {
        unsafe {
            vc_audio(
                slice.as_mut_ptr(),
                (slice.len() / 2) as u32,
                2,
                48000,
                1. + (i * 437) as f64 / 48000.,
                42,
                0.8,
            );
        }
    }
    assert!(a.iter().any(|x| x.abs() > 0.005));
    assert_eq!(a, b);
    assert!(a
        .as_chunks::<2>()
        .0
        .iter()
        .all(|p| p[0] == p[1] && p[1].abs() < 1.));
    unsafe {
        vc_audio(b.as_mut_ptr(), 96000, 2, 48000, 1., 99, 0.);
    }
    assert_eq!(a, b);
}
#[test]
fn lexical_pattern() {
    // First letter L, spacer, second letter O.
    assert!((0..5).all(|y| video::ink(0, y) && !video::ink(3, y)));
    assert!(!video::ink(1, 1) && video::ink(1, 4) && video::ink(5, 0) && !video::ink(5, 1));
}
#[test]
fn localized_effects_stride_and_shared_clock() {
    let mut original = vec![0xa1; 1616 * 240];
    let mut m = [0.; 12];
    unsafe {
        vc_fixture(original.as_mut_ptr(), 400, 240, 1616, m.as_mut_ptr());
    }
    let render = |t, e, s| {
        let mut frame = original.clone();
        unsafe {
            vc_video(frame.as_mut_ptr(), 400, 240, 1616, t, 89, m.as_ptr(), e, s);
        }
        frame
    };
    let t = (0..120).find_map(|i| tap(89, i)).unwrap() + 0.095;
    assert_eq!(render(t, 0., 0.), original);
    let shoulder = render(t, 0., 1.);
    assert_ne!(shoulder, original);
    assert_eq!(shoulder, render(t, 0., 1.));
    assert_eq!(&shoulder[..1616 * 145], &original[..1616 * 145]);
    let eyes = render(t, 1., 0.);
    assert_ne!(eyes, original);
    assert_eq!(&eyes[1616 * 138..], &original[1616 * 138..]);
    assert_ne!(eyes, render(t + 1., 1., 0.));
    for (a, b) in original
        .as_chunks::<1616>()
        .0
        .iter()
        .zip(render(t, 1., 1.).as_chunks::<1616>().0)
    {
        assert_eq!(&b[1600..], &[0xa1; 16]);
        assert_eq!(
            a.iter().skip(3).step_by(4).collect::<Vec<_>>(),
            b.iter().skip(3).step_by(4).collect::<Vec<_>>()
        );
    }
}
#[test]
fn detector_loss_or_blink_clears_landmarks() {
    let mut state = [0.; 12];
    let mut raw = [22., 23., 30., 12., 90., 23., 30., 12., 30., 90., 90., 89.];
    unsafe {
        vc_track(state.as_mut_ptr(), raw.as_ptr(), 0.1);
    }
    assert!(state[2] > 4. && state[3] > 3.);
    raw[3] = 2.;
    raw[8] = f32::NAN;
    unsafe {
        vc_track(state.as_mut_ptr(), raw.as_ptr(), 0.1);
    }
    assert_eq!(&state[..4], &[0.; 4]);
    assert_eq!(&state[8..10], &[0.; 2]);
    assert_eq!(state[4], 90.);
}
