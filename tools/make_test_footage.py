#!/usr/bin/env python3
"""Make a test shoot with KNOWN offsets: python3 tools/make_test_footage.py "Sample Shoot"
Needs numpy and ffmpeg. Expected: IMG_A 37.3 s, IMG_B 60.0 s, IMG_D 120.0 s after ZOOM0001.wav;
IMG_C_unrelated must stay unsynced; IMG_D has 90 ppm clock drift."""
import numpy as np

def speechlike(seconds, sr, seed):
    rng = np.random.default_rng(seed)
    n = int(seconds * sr)
    x = rng.standard_normal(n)
    # shape spectrum: roll off above ~3k, rumble below 100
    X = np.fft.rfft(x)
    f = np.fft.rfftfreq(n, 1 / sr)
    X *= 1 / (1 + (f / 1500.0) ** 2)
    x = np.fft.irfft(X, n)
    # syllable envelope ~4 Hz with pauses
    env = np.abs(np.convolve(rng.standard_normal(n // 200 + 3), np.ones(3) / 3, "same"))
    env = np.interp(np.arange(n), np.linspace(0, n, len(env)), env)
    env = (env > 0.35) * env
    return (x * env).astype(np.float32)

def eq_lowpass(x, sr, fc):
    X = np.fft.rfft(x)
    f = np.fft.rfftfreq(len(x), 1 / sr)
    X *= 1 / (1 + (f / fc) ** 4)
    return np.fft.irfft(X, len(x)).astype(np.float32)

def resample_ppm(x, ppm):
    """Simulate a clock running ppm fast/slow."""
    n = len(x)
    t = np.arange(n) * (1 + ppm * 1e-6)
    return np.interp(t, np.arange(n), x).astype(np.float32)
import subprocess, sys, wave
from pathlib import Path
from pathlib import Path
import numpy as np

SR = 16000

def wav(path, x, sr=SR, ch=1):
    x = np.clip(x, -1, 1)
    d = (x * 32767).astype("<i2")
    if ch == 2:
        d = np.repeat(d[:, None], 2, axis=1)
    with wave.open(str(path), "wb") as w:
        w.setnchannels(ch); w.setsampwidth(2); w.setframerate(sr); w.writeframes(d.tobytes())

def video(path, audio_wav, dur, rate, extra=()):
    subprocess.run(["ffmpeg", "-y", "-v", "error", "-f", "lavfi", "-i", f"testsrc=size=320x180:rate={rate}",
                    "-i", str(audio_wav), "-t", f"{dur}", "-c:v", "libx264", "-preset", "ultrafast", "-pix_fmt", "yuv420p",
                    *extra, "-c:a", "aac", "-b:a", "128k", str(path)], check=True)

def make(out: Path, rate="24000/1001"):
    out.mkdir(parents=True, exist_ok=True)
    rng = np.random.default_rng(3)
    base = speechlike(240, SR, 11)
    wav(out / "ZOOM0001.wav", base * 0.8 + 0.01 * rng.standard_normal(len(base)).astype(np.float32), ch=2)  # 2ch recorder
    def seg(a, b, fc, g, nz):
        s = eq_lowpass(base[int(a * SR):int(b * SR)], SR, fc) * g
        return s + nz * rng.standard_normal(len(s)).astype(np.float32)
    A = seg(37.3, 67.3, 2500, 0.25, 0.01)           # iPhone-like, single stereo stream
    wav(out / "_a.wav", A, ch=2); video(out / "IMG_A.MOV", out / "_a.wav", 30, rate)
    B = seg(60.0, 100.0, 3000, 0.5, 0.01)           # second camera, mono, overlaps A and recorder
    wav(out / "_b.wav", B, ch=1); video(out / "IMG_B.MOV", out / "_b.wav", 40, rate)
    C = speechlike(20, SR, 99) * 0.4                # unrelated clip -> must stay unsynced
    wav(out / "_c.wav", C, ch=1); video(out / "IMG_C_unrelated.MOV", out / "_c.wav", 20, rate)
    D = resample_ppm(seg(120.0, 220.0, 2800, 0.3, 0.01), 90)   # 90 ppm clock drift over 100 s
    wav(out / "_d.wav", D, ch=2); video(out / "IMG_D_drift.MOV", out / "_d.wav", 100, rate)
    for f in out.glob("_*.wav"):
        f.unlink()
    return {"IMG_A.MOV": 37.3, "IMG_B.MOV": 60.0, "IMG_D_drift.MOV": 120.0}

if __name__ == "__main__":
    print(make(Path(sys.argv[1]), sys.argv[2] if len(sys.argv) > 2 else "24000/1001"))
