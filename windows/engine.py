"""DirectShow, MediaPipe and audio adapters for the VeilCast C ABI."""
import ctypes as c
import secrets
import sys
import time
from contextlib import ExitStack, contextmanager
from dataclasses import dataclass
from pathlib import Path

import cv2
import mediapipe as mp
import numpy as np
import pyvirtualcam
import sounddevice as sd
from cv2_enumerate_cameras import enumerate_cameras
from PIL import Image, ImageDraw, ImageFont


@dataclass(frozen=True)
class Settings:
    mode: int = 1
    gaze: float = 1.0
    height: float = 0.085
    eyes: float = 0.36
    shoulders: float = 0.38
    text: str = "LOREM IPSUM DOLOR SIT AMET"
    expression: float = 0
    clicks: float = 0.37
    bypass: bool = False


def cameras():
    choices = [(cam.index, cam.name) for cam in enumerate_cameras(cv2.CAP_DSHOW)
               if cam.name != "OBS Virtual Camera"]
    built_in = ("integrated", "internal", "built-in", "встроен")
    return sorted(choices, key=lambda item: not any(s in item[1].lower() for s in built_in))


def open_camera(index):
    if index not in dict(cameras()):
        raise RuntimeError("Выбранная камера отключена")
    cap = cv2.VideoCapture(index, cv2.CAP_DSHOW)
    if not cap.isOpened():
        cap.release()
        raise RuntimeError("Камера недоступна. Проверь разрешения Windows")
    cap.set(cv2.CAP_PROP_FRAME_WIDTH, 1280)
    cap.set(cv2.CAP_PROP_FRAME_HEIGHT, 720)
    cap.set(cv2.CAP_PROP_FPS, 30)
    return cap


def virtual_camera(width, height, fps):
    if not any(cam.name == "OBS Virtual Camera" for cam in enumerate_cameras(cv2.CAP_DSHOW)):
        raise RuntimeError("Запусти windows/setup-virtual-camera.ps1")
    return pyvirtualcam.Camera(width, height, fps, fmt=pyvirtualcam.PixelFormat.BGR, backend="obs")


def _bindings():
    folder = Path(__file__).resolve().parent
    if not getattr(sys, "frozen", False):
        folder = folder.parent / "target" / "release"
    dll = c.CDLL(str(folder / "veilcast.dll"))
    p, u, f, d, seed = c.c_void_p, c.c_uint32, c.c_float, c.c_double, c.c_uint64
    frame = (p, u, u, u)

    def bind(name, result, *args):
        fn = getattr(dll, "vc_" + name)
        fn.argtypes, fn.restype = args, result

    bind("audio", None, p, u, u, u, d, seed, f)
    bind("echo_new", p, seed)
    bind("echo_free", None, p)
    bind("echo", u, p, p, p, u, f)
    bind("call_eyes_new", p)
    bind("call_eyes_free", None, p)
    bind("call_eyes_reset", None, p)
    bind("call_eyes", f, p, *frame, d, p, p, f)
    bind("call_eyes_pose", f, p, *frame, d, p, p, f, p)
    bind("call_elevation", f, f, f)
    bind("track", None, p, p, f)
    bind("shoulder_contour", u, *frame, p, p)
    bind("shoulders_masked", None, *frame, d, seed, p, f, p, u, u, u, d)
    bind("expression", None, *frame, p, f)
    bind("gaze_mode", None, *frame, d, seed, p, p, f, f, u)
    bind("video_text", None, *frame, d, seed, p, f, f, p, u, u)
    return dll


core = _bindings()


def audio_devices():
    devices = sd.query_devices()
    # PortAudio exposes names, not a reliable physical/virtual flag.
    virtual_names = ("cable", "virtual", "voicemeeter", "vb-audio", "loopback")
    def choices(direction, channels):
        return [(i, dev["name"]) for i, dev in enumerate(devices)
                if dev["max_" + direction + "_channels"] >= channels
                and sd.query_hostapis(dev["hostapi"])["name"] == "Windows WASAPI"
                and not any(word in dev["name"].lower() for word in virtual_names)]
    return choices("input", 1), choices("output", 2)


@contextmanager
def start_audio(source, sink, seed, settings_fn, report, on_click=None):
    inputs, outputs = audio_devices()
    if source not in dict(inputs) or sink not in dict(outputs):
        raise RuntimeError("Выбери микрофон и стереодинамики Windows WASAPI")
    state = core.vc_echo_new(seed)
    if not state:
        raise RuntimeError("Не удалось запустить эхо клавиш")
    previous = None
    playing = False
    def callback(indata, outdata, frames, timing, status):
        nonlocal previous, playing
        outdata.fill(0)
        settings = settings_fn()
        amount = 0.0 if settings.bypass else settings.clicks
        result = core.vc_echo(state, indata.ctypes.data, outdata.ctypes.data, frames, amount)
        active = bool(np.any(outdata))
        if on_click is not None and active and not playing:
            on_click()
        playing = active
        if result != previous:
            previous = result
            report(result)
    try:
        with sd.Stream(device=(source, sink), samplerate=48000, channels=(1, 2),
                       dtype="float32", callback=callback) as stream:
            yield stream
    finally:
        core.vc_echo_free(state)


def _strip(text):
    line = " ".join(text[:128].splitlines())
    if not line.strip():
        return np.empty((0, 0), dtype=np.uint8)
    font = ImageFont.truetype("segoeuib.ttf", size=22)
    x0, y0, x1, y1 = font.getbbox(line)
    image = Image.new("L", (x1 - x0 + 18, y1 - y0 + 2))
    ImageDraw.Draw(image).text((1 - x0, 1 - y0), line, font=font, fill=255)
    return np.asarray(image)


# MediaPipe Face Mesh with refined irises. Order in the ABI is image-left first.
_EYES = (([33, 133, 159, 145, 158, 153, 160, 144], 468, [70, 63, 105, 66, 107]),
         ([362, 263, 386, 374, 385, 380, 387, 373], 473, [336, 296, 334, 293, 300]))


def _face(points, raw):
    features = np.zeros(22, dtype=np.float32)
    for i, (contour, iris, brow) in enumerate(_EYES):
        corners = points[contour]
        left, top = corners.min(axis=0)
        right, bottom = corners.max(axis=0)
        size = (right - left, bottom - top)
        raw[4*i:4*i+4] = (*points[iris], *size)
        features[4*i:4*i+4] = ((left + right) / 2, (top + bottom) / 2, *size)
        features[8+2*i:10+2*i] = points[brow].mean(axis=0)
    features[12:18] = (*points[61], *points[291], *points[[13, 14]].mean(axis=0))
    features[18] = np.linalg.norm(points[13] - points[14])
    features[19] = np.linalg.norm(points[107] - points[336])
    return features


def _pose(points):
    # Relative face geometry is invariant under translation and resolution.
    left, right, nose = points[234], points[454], points[1]
    eyes = (points[33] + points[263]) * 0.5
    chin = points[152]
    width = float(np.linalg.norm(right - left))
    height = float(chin[1] - eyes[1])
    if not np.isfinite(points).all() or width < 20 or height < width * 0.25:
        return None, 0.0
    yaw_ratio = float((nose[0] - (left[0] + right[0]) * 0.5) / (width * 0.5))
    pitch_ratio = float((nose[1] - eyes[1]) / height)
    if abs(yaw_ratio) > 0.9 or not 0.05 < pitch_ratio < 0.95:
        return None, 0.0
    # Estimates in radians, with a conservative confidence at extreme views.
    yaw = float(np.arcsin(np.clip(yaw_ratio, -1, 1)))
    pitch = float(np.arctan((pitch_ratio - 0.48) * 1.5))
    confidence = float(np.clip((0.9 - abs(yaw_ratio)) / 0.35, 0, 1) *
                       np.clip((0.95 - pitch_ratio) / 0.2, 0, 1) *
                       np.clip((pitch_ratio - 0.05) / 0.2, 0, 1))
    return np.array([*nose, width, yaw, pitch], dtype=np.float32), confidence


class MaskCache:
    def __init__(self):
        self.mask = self.thumb = self.box = None
        self.reused = False

    def reset(self):
        self.mask = self.thumb = self.box = None
        self.reused = False

    def get(self, rgb, points, segment):
        h, w = rgb.shape[:2]
        thumb = cv2.resize(rgb, (64, 36), interpolation=cv2.INTER_AREA)
        lo, hi = points.min(axis=0), points.max(axis=0)
        box = np.array([*lo, *(hi - lo)], dtype=np.float32)
        moving = (self.thumb is None or self.box is None or
                  np.mean(np.abs(thumb.astype(np.float32) - self.thumb)) > 2.0 or
                  np.max(np.abs(box - self.box)) > max(w, h) * 0.005)
        if self.mask is None or self.reused or moving:
            self.mask = np.ascontiguousarray(segment.process(rgb).segmentation_mask * 255, dtype=np.uint8)
            self.thumb = thumb.astype(np.float32)
            self.box = box.copy()
            self.reused = False
        else:
            self.reused = True
        return self.mask, box


class Processor(ExitStack):
    def __init__(self):
        super().__init__()
        self.seed = secrets.randbits(64)
        self.track = np.zeros(12, dtype=np.float32)
        self.last = None
        self.size = None
        self.text = None
        self.mask_cache = MaskCache()
        self.last_echo = None
        self.eye_count = self.shoulder_count = self.restored = 0

    def __enter__(self):
        try:
            self.face = self.enter_context(mp.solutions.face_mesh.FaceMesh(
                max_num_faces=2, refine_landmarks=True))
            self.segment = self.enter_context(mp.solutions.selfie_segmentation.SelfieSegmentation(
                model_selection=1))
            self.state = core.vc_call_eyes_new()
            self.callback(core.vc_call_eyes_free, self.state)
        except Exception:
            self.close()
            raise
        return self

    def note_echo(self):
        self.last_echo = time.monotonic()

    def process(self, frame, seconds, settings):
        if frame.dtype != np.uint8 or frame.ndim != 3 or frame.shape[2] != 3:
            raise ValueError("Expected uint8 BGR input")
        h, w = frame.shape[:2]
        dt = seconds - self.last if self.last is not None else 0
        self.last = seconds
        self.eye_count = self.shoulder_count = self.restored = 0
        if settings.bypass or (w, h) != self.size or not 0 < dt <= 0.35:
            self.size = (w, h)
            self.track.fill(0)
            self.mask_cache.reset()
            core.vc_call_eyes_reset(self.state)
        if settings.bypass:
            return frame
        rgb = cv2.cvtColor(frame, cv2.COLOR_BGR2RGB)
        rgb.flags.writeable = False
        faces = self.face.process(rgb).multi_face_landmarks or []
        if len(faces) != 1:
            self.track.fill(0)
            self.mask_cache.reset()
            core.vc_call_eyes_reset(self.state)
            return frame
        raw = np.zeros(12, dtype=np.float32)
        points = np.array([(v.x*w, v.y*h) for v in faces[0].landmark], dtype=np.float32)
        features = _face(points, raw)
        pose, confidence = _pose(points)
        if pose is not None:
            features[20:22] = pose[3:5]
        lids = features[:8].copy()
        mask = None
        if settings.shoulders > 0:
            mask, box = self.mask_cache.get(rgb, points, self.segment)
            box /= (w, h, w, h)
            xy = np.zeros(4, dtype=np.float32)
            core.vc_shoulder_contour(mask.ctypes.data, w, h, mask.strides[0],
                                     box.ctypes.data, xy.ctypes.data)
            raw[8:] = xy * (w, h, w, h)
        else:
            self.mask_cache.reset()
        core.vc_track(self.track.ctypes.data, raw.ctypes.data, dt)
        marks = self.track.copy()
        self.eye_count = int(np.count_nonzero(marks[[2, 6]]))
        self.shoulder_count = int(np.count_nonzero(marks[[8, 10]]))
        pixels = cv2.cvtColor(frame, cv2.COLOR_BGR2BGRA)
        buf = (pixels.ctypes.data, w, h, pixels.strides[0])
        if settings.mode == 3 and settings.gaze > 0 and pose is not None:
            self.restored = core.vc_call_eyes_pose(self.state, *buf, seconds, marks.ctypes.data,
                                                   lids.ctypes.data, settings.gaze * confidence, pose.ctypes.data)
        else:
            core.vc_call_eyes_reset(self.state)
        if settings.expression:
            core.vc_expression(*buf, features.ctypes.data, settings.expression * confidence)
        elevation = core.vc_call_elevation(settings.height, self.restored)
        core.vc_gaze_mode(*buf, seconds, self.seed, marks.ctypes.data, lids.ctypes.data,
                          settings.gaze, elevation, settings.mode)
        if mask is not None:
            click_age = time.monotonic() - self.last_echo if self.last_echo is not None and settings.clicks > 0 else -1.0
            core.vc_shoulders_masked(*buf, seconds, self.seed, marks.ctypes.data, settings.shoulders,
                                     mask.ctypes.data, w, h, mask.strides[0], click_age)
        if settings.text != self.text:
            self.mask = _strip(settings.text)
            self.text = settings.text
        core.vc_video_text(*buf, seconds, self.seed, marks.ctypes.data, settings.eyes,
                           0.0, self.mask.ctypes.data, *self.mask.shape[::-1])
        return cv2.cvtColor(pixels, cv2.COLOR_BGRA2BGR)
