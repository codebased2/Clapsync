#!/usr/bin/env python3
"""Renders the README animations into docs/media/. Needs: pip install cairocffi numpy, and ffmpeg.
Run from the repository root: python3 tools/render_readme_gifs.py"""
import cairocffi as cairo, numpy as np, math, os, subprocess, sys
W, H = 960, 440
FONT = "DM Sans"
BG = (0.086, 0.094, 0.122); PANEL = (0.12, 0.13, 0.165); GRID = (1, 1, 1, 0.06)
TXT = (0.92, 0.93, 0.95); DIM = (0.58, 0.61, 0.68)
BLUE = (0.25, 0.56, 0.98); ORANGE = (0.96, 0.55, 0.20); PURPLE = (0.62, 0.40, 0.95)
TEAL = (0.12, 0.72, 0.62); GREEN = (0.20, 0.68, 0.40); RED = (0.93, 0.30, 0.33); GREY = (0.45, 0.47, 0.52)

rng = np.random.default_rng(7)
def envelope(n, seed):
    r = np.random.default_rng(seed)
    x = np.abs(np.convolve(r.standard_normal(n + 40), np.ones(9) / 9, "same"))[20:-20]
    gate = np.convolve((r.random(n) > 0.35).astype(float), np.ones(25) / 25, "same")
    e = x * (0.25 + gate)
    return e / e.max()
BASE = envelope(3000, 3)        # shared "room sound": 10 samples per time unit, 300 units

def ease(t): t = min(max(t, 0), 1); return t * t * (3 - 2 * t)
def back(t):
    t = min(max(t, 0), 1); c = 1.4; return 1 + (c + 1) * (t - 1) ** 3 + c * (t - 1) ** 2

def rrect(c, x, y, w, h, r):
    r = min(r, h / 2, w / 2)
    c.new_sub_path(); c.arc(x + w - r, y + r, r, -math.pi / 2, 0); c.arc(x + w - r, y + h - r, r, 0, math.pi / 2)
    c.arc(x + r, y + h - r, r, math.pi / 2, math.pi); c.arc(x + r, y + r, r, math.pi, 3 * math.pi / 2); c.close_path()

SYMS = set("✓✕▶♪⌘·↔")
def runs(s):
    out, cur, sym = [], "", None
    for ch in s:
        isy = ch in SYMS and ch != "·"
        if sym is None or isy == sym: cur += ch
        else: out.append((cur, sym)); cur = ch
        sym = isy
    if cur: out.append((cur, sym))
    return out

def measure(c, s, size, bold):
    w = 0
    for r, isy in runs(s):
        c.select_font_face("DejaVu Sans" if isy else FONT, cairo.FONT_SLANT_NORMAL,
                           cairo.FONT_WEIGHT_BOLD if bold else cairo.FONT_WEIGHT_NORMAL)
        c.set_font_size(size * (0.92 if isy else 1)); w += c.text_extents(r)[4]
    return w

def text(c, s, x, y, size, col=TXT, bold=False, align="left", alpha=1):
    w = measure(c, s, size, bold)
    if align == "center": x -= w / 2
    if align == "right": x -= w
    c.set_source_rgba(*col[:3], alpha)
    for r, isy in runs(s):
        c.select_font_face("DejaVu Sans" if isy else FONT, cairo.FONT_SLANT_NORMAL,
                           cairo.FONT_WEIGHT_BOLD if bold else cairo.FONT_WEIGHT_NORMAL)
        c.set_font_size(size * (0.92 if isy else 1))
        c.move_to(x, y); c.show_text(r); x += c.text_extents(r)[4]
    return w

def wave(c, env, x, y, w, h, col, alpha=0.85):
    if w < 2: return
    n = len(env); cols = max(2, int(w / 2))
    vals = [env[int(i * n / cols): max(int(i * n / cols) + 1, int((i + 1) * n / cols))].max() for i in range(cols)]
    c.set_source_rgba(*col, alpha)
    for i, v in enumerate(vals):
        bh = max(1, v * (h / 2 - 2))
        c.rectangle(x + i * w / cols, y + h / 2 - bh, max(1, w / cols - 0.6), 2 * bh)
    c.fill()

def clip(c, x, y, w, h, col, env, name, alpha=1, dashed=False, outline=None):
    rrect(c, x, y, w, h, 6); c.set_source_rgba(*col, 0.20 * alpha); c.fill_preserve()
    c.set_source_rgba(*(outline or col), 0.95 * alpha); c.set_line_width(1.5)
    if dashed: c.set_dash([5, 4])
    c.stroke(); c.set_dash([])
    c.save(); rrect(c, x, y, w, h, 6); c.clip()
    wave(c, env, x + 3, y + 4, w - 6, h - 8, col, 0.75 * alpha)
    if w > 70:
        c.select_font_face(FONT, cairo.FONT_SLANT_NORMAL, cairo.FONT_WEIGHT_BOLD); c.set_font_size(11)
        tw = measure(c, name, 11, True)
        rrect(c, x + 5, y + 4, tw + 10, 16, 4); c.set_source_rgba(0.08, 0.09, 0.12, 0.78 * alpha); c.fill()
        text(c, name, x + 10, y + 16, 11, TXT, True, alpha=alpha)
    c.restore()

def frame_base(c, title, subtitle):
    c.set_source_rgb(*BG); c.paint()
    rrect(c, 14, 14, W - 28, H - 28, 14); c.set_source_rgb(*PANEL); c.fill()
    for i, col in enumerate([(0.95, 0.36, 0.33), (0.98, 0.75, 0.22), (0.25, 0.78, 0.38)]):
        c.arc(36 + i * 18, 36, 5.5, 0, 2 * math.pi); c.set_source_rgb(*col); c.fill()
    text(c, title, W / 2, 41, 14, TXT, True, "center")
    if subtitle: text(c, subtitle, W - 34, 41, 11.5, DIM, False, "right")

def save_gif(frames_dir, out, fps=20):
    pal = f"{frames_dir}/pal.png"
    subprocess.run(["ffmpeg", "-v", "error", "-y", "-framerate", str(fps), "-i", f"{frames_dir}/f%04d.png",
                    "-vf", "palettegen=max_colors=128:stats_mode=diff", pal], check=True)
    subprocess.run(["ffmpeg", "-v", "error", "-y", "-framerate", str(fps), "-i", f"{frames_dir}/f%04d.png", "-i", pal,
                    "-lavfi", "paletteuse=dither=bayer:bayer_scale=4:diff_mode=rectangle", "-loop", "0", out], check=True)

def render(name, nframes, draw):
    d = f"/tmp/clapsync_gif_frames/{name}"
    os.makedirs(d, exist_ok=True)
    for f in range(nframes):
        surf = cairo.ImageSurface(cairo.FORMAT_RGB24, W, H); c = cairo.Context(surf)
        draw(c, f); surf.write_to_png(f"{d}/f{f:04d}.png")
    save_gif(d, f"docs/media/{name}.gif")
    print(name, os.path.getsize(f"docs/media/{name}.gif") // 1024, "KB")

# ---------------------------------------------------------------- 1. timeline syncing
TL_X, TL_W, TL_Y, ROW = 160, 760, 92, 56
SPAN = 300
tracks = [("CamA", BLUE, "video"), ("CamB", ORANGE, "video"), ("iPhone", PURPLE, "video"), ("Sound", GREEN, "audio")]
clips1 = [  # track, true start, length, name, scrambled start
    (3, 10, 270, "ZOOM0001.WAV", 5), (0, 30, 80, "A001C003.MOV", 140), (0, 160, 100, "A001C004.MOV", 10),
    (1, 55, 120, "C0004.MP4", 150), (2, 190, 70, "IMG_4127.MOV", 30), (2, 95, 40, "IMG_4125.MOV", 200)]
def X(t): return TL_X + t / SPAN * TL_W
def draw1(c, f):
    frame_base(c, "Clapsync", "illustration")
    # ruler
    for t in range(0, SPAN + 1, 30):
        c.set_source_rgba(1, 1, 1, 0.08); c.rectangle(X(t), TL_Y - 8, 1, ROW * 4 + 8); c.fill()
        text(c, f"{t // 60}:{t % 60:02d}", X(t) + 3, TL_Y - 12, 10, DIM)
    for i, (nm, col, kind) in enumerate(tracks):
        y = TL_Y + i * ROW
        rrect(c, 34, y + 4, 112, ROW - 12, 7); c.set_source_rgba(1, 1, 1, 0.05); c.fill()
        text(c, ("▶ " if kind == "video" else "♪ ") + nm, 46, y + ROW / 2 + 3, 12.5, TXT, True)
        c.set_source_rgba(1, 1, 1, 0.035); c.rectangle(TL_X, y + 4, TL_W, ROW - 12); c.fill()
    # phases: 0-14 scattered, 15-44 matching scan, 45-95 clips fly in, 96-139 hold
    order = [0, 1, 3, 2, 5, 4]
    for k in order:
        tr, ts, ln, nm, sc = clips1[k]
        col = tracks[tr][1]
        idx = order.index(k)
        p = ease((f - 45 - idx * 7) / 16) if k != 0 else ease((f - 40) / 10)
        x0 = X(sc) if k else X(ts)
        x = x0 + (X(ts) - x0) * p
        synced = p >= 0.999
        env = BASE[int(ts * 10): int((ts + ln) * 10)]
        clip(c, x, TL_Y + tr * ROW + 6, ln / SPAN * TL_W, ROW - 16, col if (synced or k == 0) else GREY, env, nm,
             1, dashed=not synced and k != 0)
        if 0 < f - 45 - idx * 7 - 16 < 6 and k:      # sync flash
            a = 1 - (f - 45 - idx * 7 - 16) / 6
            c.set_source_rgba(1, 1, 1, 0.8 * a); c.rectangle(X(ts) - 1, TL_Y - 4, 2, ROW * 4); c.fill()
    if 15 <= f < 45:   # scan line while matching
        sx = TL_X + ((f - 15) / 30) * TL_W
        g = cairo.LinearGradient(sx - 60, 0, sx, 0); g.add_color_stop_rgba(0, 0.25, 0.56, 0.98, 0); g.add_color_stop_rgba(1, 0.25, 0.56, 0.98, 0.25)
        c.set_source(g); c.rectangle(sx - 60, TL_Y - 4, 60, ROW * 4); c.fill()
    # status bar
    y = H - 62
    c.set_source_rgba(1, 1, 1, 0.05); c.rectangle(28, y - 6, W - 56, 36); c.fill()
    if f < 15: msg, prog = "Drop camera clips and audio recordings, then press Sync", None
    elif f < 30: msg, prog = f"Reading audio ({min(6, (f - 15) // 2 + 1)} of 6)…", (f - 15) / 15 * 0.3
    elif f < 45: msg, prog = "Matching waveforms…", 0.3 + (f - 30) / 15 * 0.7
    elif f < 92: msg, prog = "Placing clips by sound…", 1
    else: msg, prog = "✓  1 sync group · 6 clips synced · 4 cameras/recorders · 0.9 s", None
    if prog is not None:
        rrect(c, 44, y + 6, 180, 8, 4); c.set_source_rgba(1, 1, 1, 0.12); c.fill()
        rrect(c, 44, y + 6, 180 * prog, 8, 4); c.set_source_rgb(*BLUE); c.fill()
        text(c, msg, 238, y + 15, 12, DIM)
    else:
        text(c, msg, 44, y + 15, 12, GREEN if f >= 92 else DIM, f >= 92)
    # button
    pressed = 12 <= f < 16
    rrect(c, W - 130, y - 1, 96, 26, 7); c.set_source_rgb(*(BLUE if not pressed else (0.18, 0.42, 0.8))); c.fill()
    text(c, "Sync  ⌘R", W - 82, y + 16, 12, (1, 1, 1), True, "center")
# sync-timeline.gif is a film of the real app now: see docs/building.md

# ---------------------------------------------------------------- 2. how a match is found
REC_T0, REC_LEN, CAM_LEN, TRUTH = 0, 300, 60, 137.3
camenv = BASE[int(TRUTH * 10): int((TRUTH + CAM_LEN) * 10)] * 0.6
noise = np.abs(rng.standard_normal(600)) * 0.12
noise = np.convolve(noise, np.ones(3) / 3, "same")
def corr(lag):
    i = int(lag / 300 * 599)
    v = noise[i]
    d = abs(lag - TRUTH)
    return min(1, v + (1.0 * math.exp(-(d / 0.9) ** 2) if d < 4 else 0))
def draw2(c, f):
    frame_base(c, "How Clapsync finds a match", "illustration")
    L, R = 70, W - 70
    def XX(t): return L + t / 300 * (R - L)
    text(c, "Recorder (clean lav)", L, 84, 12, DIM)
    clip(c, XX(0), 92, XX(300) - XX(0), 58, GREEN, BASE, "ZOOM0001.WAV")
    # camera slides from 0 to truth, overshoots scanning then settles
    scan_end = 55
    if f < scan_end: lag = (f / scan_end) * 240
    elif f < 75: lag = 240 + (TRUTH - 240) * ease((f - scan_end) / 20)
    else: lag = TRUTH
    found = f >= 75
    text(c, "Camera (on-board mic: quieter, tinnier, noisy)", L, 176, 12, DIM)
    clip(c, XX(lag), 184, XX(CAM_LEN) - XX(0), 50, BLUE if found else GREY, camenv, "IMG_4127.MOV", dashed=not found)
    # correlation trace drawn up to the scanned lag
    gy, gh = 270, 100
    text(c, "Match score at every offset (GCC-PHAT)", L, gy - 8, 12, DIM)
    c.set_source_rgba(1, 1, 1, 0.05); c.rectangle(L, gy, R - L, gh); c.fill()
    upto = 240 if f >= scan_end else lag
    c.set_source_rgba(*BLUE, 0.9); c.set_line_width(1.4)
    t = 0.0; first = True
    while t <= upto:
        y = gy + gh - corr(t) * (gh - 8)
        (c.move_to if first else c.line_to)(XX(t), y); first = False; t += 0.5
    c.stroke()
    # threshold line
    th = gy + gh - 0.35 * (gh - 8)
    c.set_source_rgba(*ORANGE, 0.7); c.set_dash([4, 4]); c.move_to(L, th); c.line_to(R, th); c.stroke(); c.set_dash([])
    text(c, "trust threshold", R - 4, th - 5, 10, ORANGE, False, "right")
    if upto >= TRUTH:
        px, py = XX(TRUTH), gy + 8
        c.arc(px, py, 5, 0, 2 * math.pi); c.set_source_rgb(1, 1, 1); c.fill()
        text(c, "peak: +2:17.300  ·  confidence 473", px + 10, py + 4, 12, TXT, True)
    if found:
        a = min(1, (f - 75) / 6)
        c.set_source_rgba(1, 1, 1, 0.85 * a); c.rectangle(XX(TRUTH) - 1, 88, 2, 150); c.fill()
        text(c, "✓ synced to the sample", XX(TRUTH) + 8, 250, 12, GREEN, True, alpha=a)
render("how-matching", 120, draw2)

# ---------------------------------------------------------------- 3. repeated-music safeguard
SONG = (60, 100)
day1env = BASE[:2000]; day2env = envelope(2000, 11)
day2env = day2env.copy(); day1env = day1env.copy()
song = envelope(400, 99) * 1.0
day1env[SONG[0] * 10:SONG[1] * 10] = song
day2env[300:700] = song
def draw3(c, f):
    frame_base(c, "Same song, different day: match refused", "illustration")
    L1, L2 = 40, 500
    CAM_Y, TRY_Y, REC_Y, HOME_Y = 104, 168, 232, 168
    def X1(t): return L1 + t / 200 * 420
    def X2(t): return L2 + t / 200 * 420
    text(c, "DAY 1  ·  Dec 8", L1, 84, 12, DIM, True); text(c, "DAY 2  ·  Dec 9", L2, 84, 12, DIM, True)
    c.set_source_rgba(1, 1, 1, 0.07); c.rectangle(W / 2 - 10, 70, 1, 280); c.fill()
    x0, x1 = X1(SONG[0]), X1(SONG[1])
    c.set_source_rgba(*PURPLE, 0.15); c.rectangle(x0, CAM_Y - 6, x1 - x0, REC_Y + 52 - CAM_Y); c.fill()
    text(c, "♪ song", (x0 + x1) / 2, CAM_Y - 10, 11, PURPLE, True, "center")
    clip(c, X1(30), CAM_Y, X1(120) - X1(30), 46, BLUE, day1env[300:1200], "Canon 5D/0Z5A8331")
    clip(c, X1(0), REC_Y, 420, 46, GREEN, day1env, "Sound/ZOOM0001.WAV")
    w = 170
    home = X2(15)
    target = x0 - 40
    # the day-2 clip tries to jump to the song on day 1, is refused, and goes home
    if f < 20: x, y, st = home, HOME_Y, "home"
    elif f < 42:
        p = ease((f - 20) / 22); x, y, st = home + (target - home) * p, HOME_Y, "try"
    elif f < 80:
        x = target + math.sin((f - 42) * 1.4) * 5 * max(0, (54 - f) / 12); y, st = TRY_Y, "refused"
    elif f < 100:
        p = ease((f - 80) / 20); x, y, st = target + (home - target) * p, HOME_Y, "back"
    else: x, y, st = home, HOME_Y, "done"
    col = ORANGE if st == "done" else (RED if st == "refused" else GREY)
    if st == "done":
        clip(c, X2(0), REC_Y, 420, 46, TEAL, day2env, "Sound/ZOOM0007.WAV")
    clip(c, x, y, w, 46, col, day2env[100:900], "Day 2 canon/0Z5A8502", dashed=st != "done")
    if st == "refused":
        a = min(1, (f - 42) / 5)
        rrect(c, L1, 300, 430, 54, 8); c.set_source_rgba(0.24, 0.10, 0.12, a); c.fill()
        text(c, "✕  Refused: recorded 24 hours apart", L1 + 14, 322, 13.5, RED, True, alpha=a)
        text(c, "The sound matches the same song, but the clip's clock says Day 2.", L1 + 14, 342, 11.5, DIM, alpha=a)
    if st == "done":
        a = min(1, (f - 100) / 8)
        text(c, "✓  Synced to Day 2's own recorder", X2(0), 318, 13, GREEN, True, alpha=a)
    text(c, "Also refused: a camera overlapping itself, and matches whose sound fits two moments.",
         W / 2, H - 38, 12, DIM, False, "center")
render("safeguard", 140, draw3)
