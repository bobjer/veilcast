//! Timestamped audio bus between one mixed playback stream and independent capture clients.
//! No allocation or locks on the real-time path. A missed or overwritten sample reads as silence.
use std::sync::atomic::{AtomicU64, Ordering::SeqCst};

const SIZE: usize = 32768;
const EMPTY: u64 = u64::MAX;
struct Slot {
    stamp: AtomicU64,
    stereo: AtomicU64,
}
static BUS: [Slot; SIZE] = [const {
    Slot {
        stamp: AtomicU64::new(EMPTY),
        stereo: AtomicU64::new(0),
    }
}; SIZE];

#[no_mangle]
pub extern "C" fn vc_bus_clear() {
    for frame in &BUS {
        frame.stamp.store(EMPTY, SeqCst)
    }
}

/// # Safety
/// `stereo` is readable for two floats per frame. One writer per device.
#[no_mangle]
pub unsafe extern "C" fn vc_bus_write(first: u64, frames: u32, stereo: *const f32) {
    if stereo.is_null() || frames as usize > SIZE {
        return;
    }
    for i in 0..frames as usize {
        let n = first.wrapping_add(i as u64);
        let dst = &BUS[n as usize % SIZE];
        let pair = unsafe { std::ptr::read_unaligned(stereo.add(2 * i).cast::<u64>()) };
        dst.stamp.store(EMPTY, SeqCst);
        dst.stereo.store(pair, SeqCst);
        dst.stamp.store(n, SeqCst);
    }
}

/// # Safety
/// `stereo` must be exclusively writable for two floats per frame.
#[no_mangle]
pub unsafe extern "C" fn vc_bus_read(first: u64, frames: u32, stereo: *mut f32) {
    if stereo.is_null() {
        return;
    }
    for i in 0..frames as usize {
        let n = first.wrapping_add(i as u64);
        let src = &BUS[n as usize % SIZE];
        let before = src.stamp.load(SeqCst);
        let pair = src.stereo.load(SeqCst);
        let valid = n != EMPTY && before == n && src.stamp.load(SeqCst) == n;
        unsafe {
            std::ptr::write_unaligned(
                stereo.add(2 * i).cast::<u64>(),
                if valid { pair } else { 0 },
            );
        }
    }
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn wrapping_multiple_readers_and_missing_audio() {
        let input = [0.4f32, -0.3, 0.5, -0.6];
        let mut out = [-1.; 8];
        let first = SIZE as u64 - 1;
        unsafe {
            vc_bus_write(first, 2, input.as_ptr());
            for _ in 0..2 {
                vc_bus_read(first - 1, 4, out.as_mut_ptr());
                assert_eq!(out, [0., 0., 0.4, -0.3, 0.5, -0.6, 0., 0.]);
            }
            vc_bus_read(first - 1 + SIZE as u64, 4, out.as_mut_ptr());
            assert_eq!(out, [0.; 8]);
            vc_bus_clear();
            vc_bus_read(first - 1, 4, out.as_mut_ptr());
            assert_eq!(out, [0.; 8]);
        }
    }
}
