//! Stereo output contains only calibrated transients, never live input.
use crate::{hash, rand, strength};

const BLOCK: usize = 240; // 5 ms at 48 kHz
const LEARN: usize = 6 * 48000;
const PRE: usize = BLOCK * 2; // 10 ms before the detected block
const LEN: usize = PRE + BLOCK * 30; // 150 ms from the detected attack
const MAX: usize = 32;
const REPLAY_WINDOW: usize = 700 * 48;

// Sparse spectral power bins cover the attack without allocating or transforming a whole recording.
fn spectrum(block: &[f32]) -> [f32; 8] {
    let mut result = [0.; 8];
    for (slot, frequency) in result
        .iter_mut()
        .zip([500., 1000., 2000., 3500., 5000., 7000., 9000., 12000.])
    {
        let omega = 2. * std::f32::consts::PI * frequency / 48000.;
        let coeff = 2. * omega.cos();
        let (mut a, mut b) = (0., 0.);
        for &x in block {
            let next = x + coeff * a - b;
            b = a;
            a = next;
        }
        *slot = (a * a + b * b - coeff * a * b).max(0.);
    }
    result
}

fn cosine(a: &[f32], b: &[f32]) -> f32 {
    let (mut dot, mut aa, mut bb) = (0., 0., 0.);
    for (&x, &y) in a.iter().zip(b) {
        dot += x * y;
        aa += x * x;
        bb += y * y;
    }
    if aa > 1e-16 && bb > 1e-16 {
        dot / (aa * bb).sqrt()
    } else {
        0.
    }
}

struct Candidate {
    samples: [f32; LEN],
    filled: usize,
    spectrum: [f32; 8],
}

impl Candidate {
    fn new() -> Self {
        Self {
            samples: [0.; LEN],
            filled: 0,
            spectrum: [0.; 8],
        }
    }
}

pub struct Echo {
    bank: Vec<[f32; LEN]>,
    spectra: [[f32; 8]; MAX],
    attack_offsets: [usize; MAX],
    unused: u32,
    last_index: usize,
    last_start: usize,
    candidate: Candidate,
    history: [f32; PRE],
    pending: usize,
    attack_energy: f32,
    tail_energy: f32,
    raw: [f32; BLOCK],
    block: [f32; BLOCK],
    clock: usize,
    quiet: usize,
    floor: f32,
    prior: f32,
    seed: u64,
    index: usize,
    start: usize,
    pan: [f32; 2],
}

impl Echo {
    fn new(seed: u64) -> Self {
        Self {
            bank: Vec::with_capacity(MAX),
            spectra: [[0.; 8]; MAX],
            attack_offsets: [0; MAX],
            unused: 0,
            last_index: 0,
            last_start: usize::MAX,
            candidate: Candidate::new(),
            history: [0.; PRE],
            pending: 0,
            attack_energy: 0.,
            tail_energy: 0.,
            raw: [0.; BLOCK],
            block: [0.; BLOCK],
            clock: 0,
            quiet: BLOCK * 12,
            floor: 0.0004,
            prior: 0.,
            seed,
            index: 0,
            start: usize::MAX,
            pan: [0.; 2],
        }
    }

    fn finish_candidate(&mut self) {
        let candidate = &mut self.candidate;
        let end = candidate.filled;
        if end == 0 {
            return;
        }
        if end < PRE + 9 * BLOCK {
            candidate.samples.fill(0.);
            candidate.filled = 0;
            return;
        }
        let energy = |p: &[f32]| p.iter().map(|v| v * v).sum::<f32>();
        let hit = energy(&candidate.samples[PRE..PRE + 3 * BLOCK]);
        if self.bank.len() < MAX
            && hit > 0.
            && energy(&candidate.samples[PRE + 6 * BLOCK..PRE + 9 * BLOCK]) < 0.35 * hit
        {
            let peak = candidate.samples[..end]
                .iter()
                .fold(0f32, |a, b| a.max(b.abs()));
            for (i, v) in candidate.samples[..end].iter_mut().enumerate() {
                let fade_in = (i as f32 / 144.).min(1.);
                let fade_out = ((end - 1 - i) as f32 / 480.).min(1.);
                *v *= fade_in * fade_out * (0.30 / peak).min(16.);
            }
            let index = self.bank.len();
            self.spectra[index] = candidate.spectrum;
            self.attack_offsets[index] = PRE;
            self.bank.push(candidate.samples);
        }
        candidate.filled = 0;
        candidate.samples.fill(0.);
    }

    fn analyze(&mut self) {
        let peak = self.block.iter().fold(0f32, |a, b| a.max(b.abs()));
        let rms = (self.block.iter().map(|v| v * v).sum::<f32>() / BLOCK as f32).sqrt();
        let onset = peak > 0.003 && peak > 5.0 * self.floor && rms > 1.65 * self.floor;
        self.floor += (rms - self.floor) * if rms < self.floor { 0.16 } else { 0.055 };
        if self.clock <= LEARN {
            if onset && self.clock >= self.quiet && self.bank.len() < MAX {
                // Finish before copying another attack into the preceding release.
                self.finish_candidate();
                self.candidate.samples[..PRE].copy_from_slice(&self.history);
                self.candidate.filled = PRE;
                self.candidate.spectrum = spectrum(&self.block);
                self.quiet = self.clock + 4800;
            }
            let c = &mut self.candidate;
            if c.filled > 0 {
                c.samples[c.filled..c.filled + BLOCK].copy_from_slice(&self.raw);
                c.filled += BLOCK;
                if c.filled == LEN || self.clock == LEARN {
                    self.finish_candidate();
                }
            }
        } else if self.pending > 0 {
            let energy = self.block.iter().map(|v| v * v).sum::<f32>();
            if self.pending < 3 {
                self.attack_energy += energy;
            }
            if self.pending >= 6 {
                self.tail_energy += energy;
            }
            self.pending += 1;
            if self.pending == 9 {
                self.pending = 0;
                if self.attack_energy > 0. && self.tail_energy < self.attack_energy * 0.08 {
                    self.schedule();
                }
            }
        } else if onset && self.clock >= self.quiet && !self.bank.is_empty() {
            let attack = spectrum(&self.block);
            let similar = self.spectra[..self.bank.len()]
                .iter()
                .any(|item| cosine(&attack, item) >= 0.90);
            if similar && !self.is_replay() {
                self.attack_energy = self.block.iter().map(|v| v * v).sum();
                self.tail_energy = 0.;
                self.pending = 1;
            }
        }
    }

    fn is_replay(&self) -> bool {
        if self.last_start == usize::MAX
            || self.clock < self.last_start
            || self.clock - self.last_start > REPLAY_WINDOW + LEN
        {
            return false;
        }
        // An onset may fall anywhere in a 5 ms analysis block. Compare its samples
        // at every alignment against the last rendered attack, independent of gain.
        let offset = self.attack_offsets[self.last_index];
        let reference = &self.bank[self.last_index][offset..offset + BLOCK];
        let signal = &self.raw;
        for shift in 0..BLOCK {
            let mut dot = 0.;
            let mut xx = 0.;
            let mut yy = 0.;
            for (j, &x) in signal.iter().enumerate() {
                let k = j as isize - shift as isize;
                let y = if k >= 0 { reference[k as usize] } else { 0. };
                dot += x * y;
                xx += x * x;
                yy += y * y;
            }
            if xx > 1e-16 && yy > 1e-16 && dot * dot >= 0.64 * xx * yy {
                return true;
            }
        }
        false
    }

    fn schedule(&mut self) -> bool {
        if self.bank.is_empty()
            || self.clock < LEARN
            || (self.start != usize::MAX && self.clock < self.start + LEN)
        {
            return false;
        }
        self.seed = hash(self.seed);
        let n = self.bank.len();
        if self.unused == 0 {
            self.unused = if n == 32 { u32::MAX } else { (1u32 << n) - 1 };
        }
        let mut choices = self.unused;
        if choices.count_ones() > 1 && self.last_start != usize::MAX {
            choices &= !(1u32 << self.index);
        }
        let rank = self.seed as usize % choices.count_ones() as usize;
        self.index = (0..n)
            .filter(|i| choices & (1u32 << i) != 0)
            .nth(rank)
            .unwrap();
        self.unused &= !(1u32 << self.index);
        let pan = 0.2 + 0.6 * rand(self.seed, 1) as f32;
        self.pan = [pan.sqrt(), (1. - pan).sqrt()];
        self.start = self.clock + 864 + (rand(self.seed, 2) * 2880.) as usize;
        self.last_start = self.start;
        self.last_index = self.index;
        self.quiet = self.start + LEN + 7200;
        true
    }

    fn render(&mut self, input: &[f32], output: &mut [f32], amount: f32) -> u32 {
        let gain = strength(amount) as f32;
        for (&x, pair) in input.iter().zip(output.as_chunks_mut::<2>().0.iter_mut()) {
            let x = if x.is_finite() { x.clamp(-1., 1.) } else { 0. };
            let i = self.clock % BLOCK;
            self.raw[i] = x;
            self.block[i] = x - 0.94 * self.prior;
            self.prior = x;
            let v = if self.clock >= self.start && self.clock - self.start < LEN {
                self.bank[self.index][self.clock - self.start] * gain
            } else {
                0.
            };
            pair[0] = v * self.pan[0];
            pair[1] = v * self.pan[1];
            self.clock += 1;
            if i + 1 == BLOCK {
                self.analyze();
                if self.clock < LEARN {
                    self.history.copy_within(BLOCK..PRE, 0);
                    self.history[PRE - BLOCK..].copy_from_slice(&self.raw);
                } else if self.clock == LEARN {
                    self.history.fill(0.);
                }
            }
        }
        self.bank.len() as u32 | if self.clock >= LEARN { 256 } else { 0 }
    }
}

#[no_mangle]
pub extern "C" fn vc_echo_new(seed: u64) -> *mut Echo {
    Box::into_raw(Box::new(Echo::new(seed)))
}

/// # Safety
/// Free a live, exclusively owned vc_echo_new handle exactly once.
#[no_mangle]
pub unsafe extern "C" fn vc_echo_free(state: *mut Echo) {
    if !state.is_null() {
        drop(unsafe { Box::from_raw(state) });
    }
}

/// Schedule one click from the existing bank after calibration.
/// # Safety
/// State must be a live, exclusively owned handle.
#[no_mangle]
pub unsafe extern "C" fn vc_echo_play(state: *mut Echo) -> bool {
    if state.is_null() {
        return false;
    }
    unsafe { (*state).schedule() }
}

/// # Safety
/// State must be exclusive, mono and stereo disjoint with frames and 2*frames floats.
#[no_mangle]
pub unsafe extern "C" fn vc_echo(
    state: *mut Echo,
    mono: *const f32,
    stereo: *mut f32,
    frames: u32,
    amount: f32,
) -> u32 {
    if stereo.is_null() || frames as usize > isize::MAX as usize / 8 {
        return 0;
    }
    let output = unsafe { std::slice::from_raw_parts_mut(stereo, frames as usize * 2) };
    if mono.is_null() || state.is_null() {
        output.fill(0.);
        return 0;
    }
    unsafe {
        (*state).render(
            std::slice::from_raw_parts(mono, frames as usize),
            output,
            amount,
        )
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    fn run(chunk: usize, gain: f32) -> Vec<f32> {
        let mut e = Echo::new(123);
        let mut input = vec![0.; LEARN + 48000];
        for i in [6000, 12000, LEARN + 1200, LEARN + 18000] {
            input[i] = 0.25;
        }
        let mut out = vec![1.; input.len() * 2];
        for (x, y) in input.chunks(chunk).zip(out.chunks_mut(2 * chunk)) {
            e.render(x, y, gain);
        }
        assert_eq!(e.bank.len(), 2);
        assert!(out[..2 * (LEARN + 2000)].iter().all(|v| *v == 0.));
        out
    }
    #[test]
    fn silent_calibration_stereo_and_chunk_independence() {
        let out = run(127, 1.);
        assert_eq!(out, run(480, 1.));
        assert!(out
            .as_chunks::<2>()
            .0
            .iter()
            .any(|v| v[0] != v[1] && v[0] != 0. && v[1] != 0.));
        assert!(run(127, 0.).iter().all(|v| *v == 0.));
    }
    #[test]
    fn sustained_sound_and_empty_bank_are_silent() {
        let mut e = Echo::new(0);
        let mut out = [1.; BLOCK * 2];
        for _ in 0..1300 {
            e.render(&[0.1; BLOCK], &mut out, 1.);
            assert_eq!(out, [0.; BLOCK * 2]);
        }
        assert!(e.bank.is_empty());
    }
    #[test]
    fn spectral_matching_rejects_unlike_attack() {
        let mut e = Echo::new(3);
        let mut reference = [0.; LEN];
        for (i, x) in reference[..BLOCK].iter_mut().enumerate() {
            *x = (2. * std::f32::consts::PI * 1000. * i as f32 / 48000.).sin() * 0.1;
        }
        e.bank.push(reference);
        e.spectra[0] = spectrum(&reference[..BLOCK]);
        e.clock = LEARN + BLOCK;
        e.quiet = 0;
        for (i, x) in e.block.iter_mut().enumerate() {
            *x = (2. * std::f32::consts::PI * 7000. * i as f32 / 48000.).sin() * 0.1;
        }
        e.analyze();
        assert_eq!(e.start, usize::MAX, "different spectrum must not trigger");
        e.block.copy_from_slice(&reference[..BLOCK]);
        e.analyze();
        assert_eq!(e.pending, 1, "matching attack starts verification");
        e.block.fill(0.);
        for _ in 1..9 {
            e.analyze();
        }
        assert_ne!(e.start, usize::MAX, "decaying matching attack must trigger");
    }

    #[test]
    fn sustained_matching_attack_is_rejected() {
        let mut e = Echo::new(5);
        let mut reference = [0.; LEN];
        for (i, x) in reference[..BLOCK].iter_mut().enumerate() {
            *x = (2. * std::f32::consts::PI * 1000. * i as f32 / 48000.).sin() * 0.1;
        }
        e.bank.push(reference);
        e.spectra[0] = spectrum(&reference[..BLOCK]);
        e.clock = LEARN + BLOCK;
        e.quiet = 0;
        e.block.copy_from_slice(&reference[..BLOCK]);
        for _ in 0..9 {
            e.analyze();
        }
        assert_eq!(e.start, usize::MAX);
        assert_eq!(e.pending, 0);
    }

    #[test]
    fn replay_correlation_is_gain_and_alignment_independent_within_window() {
        let mut e = Echo::new(4);
        let mut reference = [0.; LEN];
        for i in 0..40 {
            reference[i] = ((i * 17 % 31) as f32 - 15.) / 50.;
        }
        e.bank.push(reference);
        e.last_index = 0;
        e.last_start = LEARN;
        for i in 0..40 {
            e.raw[80 + i] = -0.2 * reference[i];
        }
        e.clock = LEARN + REPLAY_WINDOW;
        assert!(e.is_replay());
        e.raw[80..120].reverse();
        assert!(
            !e.is_replay(),
            "unrelated sound must not be rejected as replay"
        );
        e.raw[80..120].reverse();
        e.clock = LEARN + REPLAY_WINDOW + LEN + 1;
        assert!(
            !e.is_replay(),
            "old sounds must not be suppressed indefinitely"
        );
    }

    #[test]
    fn captures_history_tail_and_overlapping_hits() {
        let mut e = Echo::new(7);
        let mut input = vec![0.; 21000];
        input[5800] = 0.002;
        input[6000] = 0.3;
        input[9000] = 0.01;
        input[12000] = 0.3;
        let mut output = vec![0.; input.len() * 2];
        e.render(&input, &mut output, 1.);
        assert_eq!(e.bank.len(), 2);
        assert!(e.bank[0][..PRE].iter().any(|x| *x != 0.));
        assert!(e.bank[0][PRE + 10 * BLOCK..].iter().any(|x| *x != 0.));
        assert_eq!(e.bank[0][0], 0.);
        assert_eq!(e.bank[0][LEN - 1], 0.);
        assert!(e.bank[0][PRE + 6000..].iter().all(|&x| x == 0.));
        assert!(e.bank[1][PRE] > 0.2);
    }

    #[test]
    fn bank_is_exhausted_before_repeating() {
        let mut e = Echo::new(42);
        for _ in 0..5 {
            e.bank.push([0.; LEN]);
        }
        e.clock = LEARN;
        let mut seen = 0u32;
        for _ in 0..5 {
            assert!(e.schedule());
            assert_eq!(seen & (1 << e.index), 0);
            seen |= 1 << e.index;
            e.clock = e.start + LEN;
        }
        assert_eq!(seen.count_ones(), 5);
    }

    #[test]
    fn replay_correlates_against_captured_attack_offset() {
        let mut e = Echo::new(4);
        let mut reference = [0.; LEN];
        for i in 0..40 {
            reference[PRE + i] = ((i * 17 % 31) as f32 - 15.) / 50.;
        }
        e.bank.push(reference);
        e.attack_offsets[0] = PRE;
        e.last_start = LEARN;
        for i in 0..40 {
            e.raw[80 + i] = 0.2 * reference[PRE + i];
        }
        e.clock = LEARN + REPLAY_WINDOW;
        assert!(e.is_replay());
    }

    #[test]
    fn force_play_requires_calibration_and_emits_bank() {
        let mut e = Echo::new(5);
        assert!(!unsafe { vc_echo_play(&mut e) });
        let mut reference = [0.; LEN];
        reference[0] = 0.2;
        e.bank.push(reference);
        assert!(!unsafe { vc_echo_play(&mut e) });
        e.clock = LEARN;
        assert!(unsafe { vc_echo_play(&mut e) });
        assert!(!unsafe { vc_echo_play(&mut e) });
        let input = [0.; 6000];
        let mut output = [0.; 12000];
        e.render(&input, &mut output, 1.);
        assert!(output.iter().any(|x| *x != 0.));
        assert!(!unsafe { vc_echo_play(std::ptr::null_mut()) });
    }

    #[test]
    fn delayed_replay_does_not_retrigger() {
        let mut e = Echo::new(97);
        let mut x = [0.; BLOCK];
        let mut y = [0.; BLOCK * 2];
        let mut nonzero = 0;
        for i in 0..1500 {
            if i == 50 || i == 1250 {
                x[12] = 0.3;
            }
            e.render(&x, &mut y, 1.);
            for (a, b) in x.iter_mut().zip(y.as_chunks::<2>().0.iter()) {
                *a = b[0];
            }
            if x.iter().any(|v| *v != 0.) {
                nonzero += 1;
            }
        }
        assert_eq!(nonzero, 1);
    }
}
