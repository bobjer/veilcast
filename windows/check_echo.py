"""Offline stereo smoke test using the Windows audio callback, without opening hardware."""
import sys
from unittest.mock import patch
import numpy as np
import engine


def run():
    captured = []
    status = []

    class TestStream:
        def __init__(self, callback, **kwargs):
            self.callback = callback

        def __enter__(self):
            clicks = np.zeros((48000 * 9, 1), np.float32)
            for k, start in enumerate(range(9600, len(clicks) - 1200, 9600)):
                t = np.arange(1200) / 48000
                clicks[start:start + len(t), 0] = (
                    0.25 * np.sin(2 * np.pi * (700 + 110 * (k % 10)) * t) * np.exp(-260 * t))
            for start in range(0, len(clicks), 480):
                out = np.full((480, 2), np.nan, np.float32)
                self.callback(clicks[start:start + 480], out, len(out), None, None)
                captured.append(out)
            return self

        def __exit__(self, *args):
            pass

    with patch.object(engine, "audio_devices", return_value=([(1, "in")], [(2, "out")])), \
            patch.object(engine.sd, "Stream", TestStream):
        with engine.start_audio(1, 2, 89, engine.Settings, status.append):
            pass
    samples = np.concatenate(captured)
    assert status[-1] & 256 and status[-1] & 255
    assert np.isfinite(samples).all() and not samples[:288000].any()
    out = samples[288000:]
    assert np.all(np.max(np.abs(out), axis=0) > 0)
    assert not np.allclose(out[:, 0], out[:, 1])
    print("learned", status[-1] & 255, "stereo peak", np.max(np.abs(out), axis=0))
    return out


if __name__ == "__main__":
    out = run()
    if len(sys.argv) == 2:
        import wave
        with wave.open(sys.argv[1], "wb") as file:
            file.setparams((2, 2, 48000, 0, "NONE", "PCM"))
            file.writeframes((out * 32767).astype("<i2").tobytes())
