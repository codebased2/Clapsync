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

### Level

Each signal is divided by its own loudness over the last half second. Without this, one door slam in each of
two unrelated clips can look like a perfect match.

### Search

Clapsync uses **GCC-PHAT** (generalised cross-correlation with phase transform), the method behind microphone
arrays. Both signals are turned into frequencies, every frequency between 100 Hz and 1.8 kHz gets equal
weight, and the result is a curve with one value per possible offset. Peaks are places where the recordings
might line up.

One peak proves little: a shared thump, a looped beat or the same song at another moment makes a tall one too.
So the best **six** offsets go on to the next step. If none survives, files longer than 150 seconds are searched
again in 90-second pieces, because clock drift blurs the peak of a long take.

### Check

The overlap at each candidate offset is cut into windows of up to 4 seconds, as many as 120 spread from start to
end. Each window is asked, on its own, where it lines up. Then Clapsync counts how many agree to within 25 ms,
allowing for a small steady clock drift.

| Windows that agree | Meaning |
|---|---|
| under 30% | the two clips don't really overlap there |
| 50% | default cut-off (*Match strictness*) |
| over 90% | typical real match |

On a real four-hour dance show with three cameras, every true match agreed on at least 93% of its windows and the
best wrong one reached 31%. Overlaps under about 24 seconds have fewer windows, so when there are only 3 to 5 of
them, all must agree. At least 3 seconds of overlap are needed.

### Clock drift

Two devices never run at exactly the same speed. The slope of the agreeing windows is the drift. The clip is
placed so the **middle** of the overlap is exact, which halves the error at the ends. You get a warning if an end
is more than a frame off.

## 4. Deciding what to compare

- Two clips from the same camera are never compared: a camera can't record two clips at once.
- Everything else is compared, longest files first.
- Once two clips are in the same sync group, their relation is known. Later pairs are only checked at the
  predicted offset, which takes a fraction of the time.
- Results are kept in the [sync cache](user-guide.md#the-sync-cache-clapsynctemp).

## 5. Building sync groups

Every accepted match is a link between two clips with an offset and the share of windows that agreed. Clips connected by links
form a **sync group**.

Links are used **strongest first** (a maximum spanning forest, Kruskal-style). Before a link joins two sets
of clips, the combined placement is checked against what is physically possible:

| Check | Rule |
|---|---|
| A camera can't overlap itself | Two clips from the same camera may not overlap by more than 0.5 s (except an exact duplicate, such as a `.MOV` and its `.mp4` copy). |
| Camera clock | For the same camera, recording times must agree with the sync placement within 5 minutes. Camera originals only. |
| Different days | Clips recorded within 30 days of each other may not be placed more than 13 hours away from what their clocks say. That catches day mix-ups but still allows a camera set to the wrong time zone, or a camera whose clock was never set. |

Recording times are only used for **camera originals**. An original is finished the moment recording stops, so
its modified time equals its created time plus its length. A re-exported or converted clip fails that test: its
date is the day it was exported, and using it would throw out correct matches.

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

`matches.json` maps each pair of clip keys to its offset, the windows checked, how many agreed, the overlap and
the drift. Changing *Match strictness* re-judges the saved results without comparing again.
