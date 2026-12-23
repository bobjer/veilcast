"""Offline contract tests. Never opens a capture device."""
import queue
import unittest
from types import SimpleNamespace
from unittest.mock import Mock, patch

import cv2
import numpy as np

import engine
import veilcast


class ContractTests(unittest.TestCase):
    @patch("engine.enumerate_cameras")
    def test_devices(self, devices):
        devices.return_value = [
            SimpleNamespace(index=0, name="USB"),
            SimpleNamespace(index=1, name="OBS Virtual Camera"),
            SimpleNamespace(index=2, name="Integrated Webcam"),
        ]
        self.assertEqual(engine.cameras(), [(2, "Integrated Webcam"), (0, "USB")])
        devices.assert_called_with(cv2.CAP_DSHOW)
        with self.assertRaises(RuntimeError):
            engine.open_camera(1)

    def test_pose_geometry_translation_and_unreliable_face(self):
        points = np.zeros((478, 2), dtype=np.float32)
        points[234], points[454] = (20, 40), (120, 40)
        points[33], points[263] = (40, 35), (100, 35)
        points[1], points[152] = (70, 59), (70, 85)
        pose, confidence = engine._pose(points)
        self.assertGreater(confidence, 0.9)
        shifted, _ = engine._pose(points + (10, 5))
        np.testing.assert_allclose(shifted[2:], pose[2:], atol=1e-6)
        points[1, 0] += 25
        turned, _ = engine._pose(points)
        self.assertGreater(turned[3], pose[3])
        points[454] = points[234]
        self.assertIsNone(engine._pose(points)[0])

    def test_mask_reuses_only_next_still_frame_and_resets_on_motion(self):
        cache = engine.MaskCache()
        segment = SimpleNamespace(process=Mock(return_value=SimpleNamespace(
            segmentation_mask=np.ones((72, 128), dtype=np.float32))))
        image = np.zeros((72, 128, 3), dtype=np.uint8)
        points = np.array([[20, 20], [90, 60]], dtype=np.float32)
        cache.get(image, points, segment)
        cache.get(image, points, segment)
        self.assertEqual(segment.process.call_count, 1)
        cache.get(image, points, segment)
        self.assertEqual(segment.process.call_count, 2)
        cache.get(image, points + 4, segment)
        self.assertEqual(segment.process.call_count, 3)
        cache.reset()
        cache.get(image, points, segment)
        self.assertEqual(segment.process.call_count, 4)

    def test_loopback_requires_identifier_and_image(self):
        image = np.full((360, 640, 3), 120, np.uint8)
        reader = SimpleNamespace(events=queue.Queue(), frames=queue.Queue())
        matches = set()
        refs = [veilcast.thumbnail(image) for _ in range(90)]
        for i in range(90):
            tagged = veilcast.thumbnail(veilcast.tagged(image, i))
            self.assertEqual(veilcast.decode(tagged), i)
        reader.frames.put(veilcast.thumbnail(image))
        reader.frames.put(veilcast.thumbnail(veilcast.tagged(image // 2, 12)))
        for _ in range(5):
            reader.frames.put(veilcast.thumbnail(veilcast.tagged(image, 77)))
        veilcast._match_frames(reader, refs, matches)
        self.assertEqual(matches, {77})
        self.assertTrue(np.all(image == 120))

    def test_off_and_reset_on_video(self):
        cap = cv2.VideoCapture("build/fixtures/akiyo.mp4")
        try:
            ok, frame = cap.read()
            if not ok:
                self.skipTest("Local Akiyo fixture unavailable")
        finally:
            cap.release()
        with engine.Processor() as proc:
            original = frame.copy()
            off = engine.Settings(mode=0, eyes=0, shoulders=0, expression=0)
            self.assertTrue(np.array_equal(proc.process(frame, 0, off), original))
            for mode in (1, 2, 3, 4):
                result = proc.process(frame, mode / 30, engine.Settings(mode=mode, eyes=0, shoulders=0))
                self.assertFalse(np.array_equal(result, original))
                self.assertEqual(proc.eye_count, 2)
            text = engine.Settings(mode=0, text="Тест", eyes=1, shoulders=0, expression=0.5)
            self.assertFalse(np.array_equal(proc.process(frame, 0.2, text), original))
            self.assertTrue(np.array_equal(proc.process(frame, 0.3, engine.Settings(bypass=True)), original))
            self.assertTrue(np.array_equal(frame, original))
            self.assertFalse(np.any(proc.track))

    @patch("engine.sd.query_hostapis", return_value={"name": "Windows WASAPI"})
    @patch("engine.sd.query_devices")
    def test_echo_devices_exclude_virtual_and_mono_outputs(self, devices, _host):
        def device(name, inputs=0, outputs=0):
            return {"name": name, "hostapi": 0, "max_input_channels": inputs, "max_output_channels": outputs}
        devices.return_value = [device("Microphone", 1), device("Speakers", outputs=2),
                                device("CABLE Output (VB-Audio Virtual Cable)", 2),
                                device("CABLE Input (VB-Audio Virtual Cable)", outputs=2),
                                device("Mono output", outputs=1)]
        self.assertEqual(engine.audio_devices(), ([(0, "Microphone")], [(1, "Speakers")]))

    def test_echo_rust_calibration_and_no_microphone_passthrough(self):
        state = engine.core.vc_echo_new(89)
        self.assertTrue(state)
        try:
            # Irregular block sizes exercise the same ABI as the sounddevice callback.
            samples = np.zeros(48000 * 7, dtype=np.float32)
            for at in range(24000, 48000 * 6, 12000):
                samples[at:at + 64] = np.hanning(128)[:64] * 0.7
            outputs = []
            results = []
            position = 0
            sizes = (127, 480, 1024, 257)
            while position < len(samples):
                count = min(sizes[len(results) % len(sizes)], len(samples) - position)
                mono = np.ascontiguousarray(samples[position:position + count])
                stereo = np.full((count, 2), 1.0, dtype=np.float32)
                results.append(engine.core.vc_echo(state, mono.ctypes.data, stereo.ctypes.data, count, 0.0))
                outputs.append(stereo)
                position += count
            self.assertTrue(results[-1] & 0x100)
            self.assertGreater(results[-1] & 0xff, 0)
            self.assertTrue(np.isfinite(np.concatenate(outputs)).all())
            self.assertEqual(float(np.max(np.abs(np.concatenate(outputs)))), 0.0)
        finally:
            engine.core.vc_echo_free(state)

    def test_synthetic_audio(self):
        pcm = np.zeros((48000 * 4, 2), dtype=np.float32)
        engine.core.vc_audio(pcm.ctypes.data, len(pcm), 2, 48000, 0, 89, 1.0)
        self.assertTrue(np.isfinite(pcm).all())
        self.assertGreater(np.abs(pcm).max(), 0.0)


if __name__ == "__main__":
    unittest.main()
