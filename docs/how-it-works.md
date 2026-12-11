# How Clapsync works

Clapsync lines up clips by finding the same sound in two recordings. Here is what happens, step by step.

## 1. Reading the files

Each file is opened with Apple's AVFoundation, the framework QuickTime Player uses. Clapsync reads:

- duration, the exact frame rate (from the track's minimum frame duration, so 23.976 and 24 are told apart),
  resolution with rotation applied, and the recording date;
- every audio stream: how many there are, channels per stream, sample rate.

Formats AVFoundation can't open (AVCHD `.MTS`, MKV…) go to `ffprobe`/`ffmpeg`, if installed.

## 2. Turning sound into something comparable

For matching, each file's audio is:

1. decoded and mixed to **mono at 8 kHz**. All streams and channels are summed, so nothing is missed;
2. filtered and **reduced to 4 kHz**, which keeps everything up to about 1.9 kHz: speech, claps, room sound;
3. **centred and tapered**: the first and last second fade in and out. Without this, two unrelated clips with
   the same steady hum can look like a match at their start points.

An hour of audio becomes about 14 million numbers, about 55 MB of memory.

## 3. Finding the offset between two recordings

Clapsync uses **GCC-PHAT** (generalised cross-correlation with phase transform), the method behind microphone
arrays and acoustic positioning:

1. both signals are transformed into frequencies (FFT, using Apple's Accelerate framework);
2. their cross-spectrum is **whitened**: every frequency gets equal weight, so loudness, mic colour and EQ stop
   mattering and only timing is left;
3. only **100 Hz–1.9 kHz** is kept, which cuts rumble, wind and hiss;
4. transforming back gives a curve with one value per possible offset. The highest peak is where the
   recordings line up;
5. the peak is refined between samples (parabolic fit), for accuracy well under a millisecond.

### Confidence

A peak is only trusted if it stands far above everything else. Clapsync measures the
**peak-to-sidelobe ratio**: the peak's height above the average of all other offsets, in standard deviations.

| Score | Meaning |
|---|---|
| 7–9 | Typical for audio that doesn't actually overlap |
| 14 | Default cut-off (*Match strictness*) |
| 20–1000 | Real matches. Clean speech recorded by two devices usually scores in the hundreds |

At least 2 seconds of overlap are required.

### Ambiguous matches

If the best offset has a rival more than a second away that is at least 70% as strong (the same song played
twice, a repeated announcement), the confidence is cut sharply. Above 90% the match is discarded. A match
that could be in two places is never trusted.

### Long takes and clock drift

Two devices never run at exactly the same speed. Over a 30-minute take, 30 parts per million adds up to 54 ms,
which smears the peak. If a whole-clip match fails, Clapsync retries with 90-second pieces from the start,
middle and end of the clip.

For every accepted match it measures the offset again near the **start** and near the **end** of the overlap.
The difference is the drift, reported in milliseconds and parts per million. Drift over one frame is shown as a
warning.

## 4. Deciding what to compare

Comparing every file with every other file grows fast (100 files = 4,950 pairs), so Clapsync is selective:

1. every **recorder** (audio-only file) is compared with **everything**;
2. **cameras** are compared with each other too, so a camera that never overlaps the recorder still syncs
   through another camera.

All pairs are compared, because a wrong match can't be ruled out until grouping (below); results are kept
in the [sync cache](user-guide.md#the-sync-cache-clapsynctemp), so this only costs time once. The
recorder's transform is computed once per size and reused, and comparisons run on all CPU cores, limited so
memory stays under about 1.6 GB.

## 5. Building sync groups

Every accepted match is a link between two clips with an offset and a confidence. Clips connected by links
form a **sync group**.

Links are used **strongest first** (a maximum spanning forest, Kruskal-style). Before a link joins two sets
of clips, the combined placement is checked against what is physically possible:

| Check | Rule |
|---|---|
| A camera can't overlap itself | Two clips from the same camera may not overlap by more than 0.5 s (except an exact duplicate, such as a `.MOV` and its `.mp4` copy). |
| Camera clock | For the same camera, recording times from file metadata must agree with the sync placement within 5 minutes. |
| Different days | Clips recorded within 30 days of each other (by metadata) may not be placed more than 13 hours away from what their clocks say. That catches day mix-ups but still allows a camera set to the wrong time zone, or a camera whose clock was never set. |

A link that fails is refused and listed with its reason. Then:

- the **longest recorder** (or the longest clip, if there's no recorder) is the anchor at time 0;
- links not used for placement are checked: off by 0.1–2 s gives a consistency warning; off by more means
  a wrong match (usually repeated music) and it's listed as ignored.

Clips with no accepted match are **unsynced**. They are never guessed.

## 6. Building the timeline

- Each file gets a **camera** name from its folder, skipping card folders like `DCIM`, `100CANON` or
  `PRIVATE`, or from its filename prefix (`A001…` → A).
- Groups are laid out in **recording order** with a 2-second gap.
- Each camera gets **one track**. It only gets a second if two of its clips overlap.
- Unsynced clips go at the end of their camera's track.

The same layout is shown in the window and written to the XML, so what you see is what Premiere gets. See
[Premiere XML details](premiere-xml.md) for the export.

## 7. The sync cache

Analysis audio is saved per clip as a `.clap` file in a `ClapsyncTemp` folder beside it, and match results
as `matches.json`.

`.clap` layout (little-endian): `"CLAP"`, version, a 16-character key from the clip's name, size and
modification time, sample rate (4000), sample count, scale, envelope length, then the 4 kHz signal as 16-bit
integers and the waveform envelope as bytes. A clip whose key no longer matches is re-read.

`matches.json` maps each pair of clip keys to its offset, confidence, overlap and drift, and whether every
search was tried. A cached "no match" is only reused if the search was complete, so lowering *Match
strictness* re-examines pairs that could now pass.
