#!/usr/bin/env python3
"""Make a small multi-camera shoot in camera folders, with known positions, plus the traps that used to
fool the sync engine: python3 tools/make_demo_shoot.py "Demo Shoot"   (needs numpy and ffmpeg)

 * three cameras and a recorder that start and stop at different times;
 * one loud bang in several clips that don't overlap (a shared thump is not a match);
 * the same song at two moments of the show (matching the song is not enough);
 * a clip from somewhere else, which has to stay unsynced."""
import json, sys
from pathlib import Path
import numpy as np
sys.path.insert(0, str(Path(__file__).parent))
from make_test_footage import SR, speechlike, eq_lowpass, resample_ppm, wav, video

LEN = 300
CLIPS = [  # folder/name, start, length, tone, level, noise, ppm
    ("CamA/A001C003.MOV", 30, 80, 2600, .5, .010, 0), ("CamA/A001C004.MOV", 160, 100, 2600, .5, .010, 0),
    ("CamB/C0004.MP4", 55, 120, 3000, .4, .015, 60),
    ("iPhone/IMG_4125.MOV", 95, 40, 2000, .3, .020, 0), ("iPhone/IMG_4127.MOV", 190, 70, 2000, .3, .020, 0)]

def main(out):
    rng = np.random.default_rng(5)
    room = speechlike(LEN, SR, 21) * (0.35 + 0.65 * np.clip(np.sin(np.arange(LEN * SR) / SR / 7) + .6, 0, 1))
    song = speechlike(25, SR, 77) * 1.3
    for t in (60, 200):
        room[t * SR:(t + 25) * SR] += song.astype(room.dtype)
    truth = {}
    def put(name, x, dur):
        p = out / name; p.parent.mkdir(parents=True, exist_ok=True)
        tmp = p.with_suffix(".tmp.wav"); wav(tmp, x, ch=2)
        if p.suffix.upper() == ".WAV": tmp.rename(p)
        else: video(p, tmp, dur, "24000/1001"); tmp.unlink()
    put("Sound/ZOOM0001.WAV", room[10 * SR:285 * SR] * .8, 275); truth["ZOOM0001.WAV"] = 10
    for name, a, n, fc, g, nz, ppm in CLIPS:
        x = eq_lowpass(room[a * SR:(a + n) * SR], SR, fc) * g
        x = x + nz * rng.standard_normal(len(x)).astype(np.float32)
        if ppm: x = resample_ppm(x, ppm)
        x[2 * SR:2 * SR + 200] += .95                      # the same bang, 2 s into every camera clip
        put(name, x, n); truth[Path(name).name] = a
    x = speechlike(35, SR, 99) * .4; x[2 * SR:2 * SR + 200] += .95
    put("iPhone/IMG_4130.MOV", x, 35); truth["IMG_4130.MOV"] = None
    (out / "truth.json").write_text(json.dumps(truth, indent=1))
    print(truth)

if __name__ == "__main__":
    main(Path(sys.argv[1]))
