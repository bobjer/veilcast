"""VeilCast entry point and offline video verification."""
import argparse
import json
import queue
import threading
import time
from contextlib import ExitStack

import cv2
import numpy as np

from engine import Processor, Settings, virtual_camera


def thumbnail(frame):
    return cv2.resize(frame, (64, 36), interpolation=cv2.INTER_AREA).astype(np.float32)


def tagged(frame, number):
    # Only on the explicit loopback test stream. Saved video and calls stay clean.
    pattern = np.unpackbits(np.array([0xA5, number], dtype=np.uint8))
    copy = frame.copy()
    h, w = copy.shape[:2]
    if w < 256 or h < 144:
        raise ValueError("Loopback test needs a video of at least 256x144")
    for i, bit in enumerate(pattern):
        copy[:h//12, i*w//16:(i+1)*w//16] = 255 * int(bit)
    return copy


def decode(image):
    bits = image[1, 2::4].mean(axis=1)
    if np.any((bits > 60) & (bits < 195)):
        return None
    prefix, index = np.packbits(bits > 128)
    return int(index) if prefix == 0xA5 else None


def camera_index():
    from cv2_enumerate_cameras import enumerate_cameras

    matches = [camera.index for camera in enumerate_cameras(cv2.CAP_DSHOW)
               if camera.name == "OBS Virtual Camera"]
    if len(matches) != 1:
        raise RuntimeError("Expected exactly one OBS Virtual Camera; found %d" % len(matches))
    return matches[0]


class LoopbackReader:
    def __init__(self, index):
        self.index = index
        self.frames = queue.Queue(maxsize=4)
        self.events = queue.Queue()
        self.stop = threading.Event()
        self.thread = threading.Thread(target=self._read, daemon=True)

    def start(self):
        self.thread.start()

    def _read(self):
        capture = None
        try:
            capture = cv2.VideoCapture(self.index, cv2.CAP_DSHOW)
            if not capture.isOpened():
                raise RuntimeError("Cannot open OBS Virtual Camera")
            self.events.put("opened")
            while not self.stop.is_set():
                ok, frame = capture.read()
                if not ok or frame is None:
                    raise RuntimeError("Cannot read OBS Virtual Camera")
                item = thumbnail(frame)
                try:
                    self.frames.put_nowait(item)
                except queue.Full:
                    try:
                        self.frames.get_nowait()
                        self.frames.put_nowait(item)
                    except (queue.Empty, queue.Full):
                        pass
        except Exception as exc:
            self.events.put("error: " + str(exc))
        finally:
            if capture is not None:
                capture.release()

    def close(self):
        self.stop.set()
        self.thread.join(timeout=1.0)


def test_video(path, output_path, verify_camera):
    capture = cv2.VideoCapture(path)
    if not capture.isOpened():
        capture.release()
        raise RuntimeError("Cannot open input video")
    writer = None
    reader = None
    results = {"frames": 0, "changed_frames": 0, "eye_detections": 0,
               "shoulder_detections": 0, "restored_max": 0.0}
    references = []
    matched = set()
    try:
        fps = capture.get(cv2.CAP_PROP_FPS)
        if not np.isfinite(fps) or fps < 1 or fps > 120:
            fps = 30.0
        with ExitStack() as stack:
            processor = stack.enter_context(Processor())
            cam = None
            deadline = time.monotonic() + 20.0
            start = time.monotonic()
            for number in range(90):
                ok, frame = capture.read()
                if not ok or frame is None:
                    break
                processed = processor.process(frame.copy(), number / fps, Settings(mode=3))
                if processed is None or processed.shape != frame.shape:
                    raise RuntimeError("Processor returned an invalid frame")
                results["frames"] += 1
                if np.any(processed != frame):
                    results["changed_frames"] += 1
                results["eye_detections"] += int(processor.eye_count)
                results["shoulder_detections"] += int(processor.shoulder_count)
                results["restored_max"] = max(results["restored_max"], float(processor.restored))
                height, width = processed.shape[:2]
                if output_path and writer is None:
                    writer = cv2.VideoWriter(output_path, cv2.VideoWriter_fourcc(*"mp4v"), fps, (width, height))
                    if not writer.isOpened():
                        raise RuntimeError("Cannot open output video")
                if writer is not None:
                    writer.write(processed)
                if verify_camera:
                    if cam is None:
                        cam = stack.enter_context(virtual_camera(width, height, fps))
                        reader = LoopbackReader(camera_index())
                        reader.start()
                        stack.callback(reader.close)
                    references.append(thumbnail(processed))
                    sent = tagged(processed, number)
                    cam.send(sent)
                    _match_frames(reader, references, matched)
                    # Continue sending while the reader starts, without blocking on capture.
                    end = min(deadline, start + (number + 1) / min(fps, 30.0))
                    while time.monotonic() < end:
                        _match_frames(reader, references, matched)
                        time.sleep(0.005)
                    if time.monotonic() >= deadline:
                        raise RuntimeError("OBS loopback timed out")
            if verify_camera:
                if cam is None:
                    raise RuntimeError("No frames available for OBS loopback")
                # Keep the virtual device fed while delayed capture frames arrive.
                end = min(deadline, time.monotonic() + 3.0)
                while time.monotonic() < end and len(matched) < 3:
                    cam.send(sent)
                    _match_frames(reader, references, matched)
                    time.sleep(1 / min(fps, 30.0))
                _match_frames(reader, references, matched)
                results["loopback_distinct_matches"] = len(matched)
                if len(matched) < 3:
                    raise RuntimeError(f"Only {len(matched)} distinct frames matched OBS output")
            if not results["frames"] or not results["changed_frames"]:
                raise RuntimeError("No changed frames detected")
            if not results["eye_detections"]:
                raise RuntimeError("No eye detections")
    finally:
        if writer is not None:
            writer.release()
        capture.release()
    results["seconds"] = round(time.monotonic() - start, 3)
    return results


def _match_frames(reader, references, matched):
    try:
        while True:
            event = reader.events.get_nowait()
            if event.startswith("error:"):
                raise RuntimeError(event)
    except queue.Empty:
        pass
    try:
        while True:
            image = reader.frames.get_nowait()
            number = decode(image)
            # Check the actual image separately from the frame identifier.
            if number is not None and number < len(references):
                if np.mean(np.abs(image[4:] - references[number][4:])) < 8.0:
                    matched.add(number)
    except queue.Empty:
        pass


def main():
    parser = argparse.ArgumentParser(description="VeilCast")
    checks = parser.add_mutually_exclusive_group()
    checks.add_argument("--check-ui", action="store_true")
    checks.add_argument("--check-controls", action="store_true")
    parser.add_argument("--test-video", metavar="PATH")
    parser.add_argument("--output", metavar="PATH")
    parser.add_argument("--verify-camera", action="store_true")
    args = parser.parse_args()
    if (args.check_ui or args.check_controls) and (args.test_video or args.output or args.verify_camera):
        parser.error("--check-ui cannot be combined with video options")
    if not args.test_video and (args.output or args.verify_camera):
        parser.error("--output and --verify-camera require --test-video")
    if args.test_video:
        try:
            result = test_video(args.test_video, args.output, args.verify_camera)
            print(json.dumps(result, ensure_ascii=True, allow_nan=False))
            return 0
        except Exception as exc:
            print(json.dumps({"error": str(exc)}, ensure_ascii=True))
            return 1
    import studio
    studio.run(check=args.check_ui, headless=args.check_controls)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
