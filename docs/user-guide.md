# Clapsync User Guide

## 1. Before you start: organise the footage

Clapsync works out which camera shot each file from the folders, so a little order pays off:

```
Shoot Day 1/
├── CamA/          ← everything from camera A (card folders inside are fine)
├── CamB/
├── iPhone/
└── Sound/         ← recorder files (Zoom, Tascam, Sound Devices…)
```

- Card structures can stay as they are. `CamA/DCIM/100CANON/MVI_0001.MOV` is recognised as **CamA**, because
  folders such as `DCIM`, `100CANON`, `PRIVATE`, `M4ROOT`, `CLIP`, `XDROOT`, `AVCHD`, `BDMV` and `STREAM` are
  skipped.
- If you dump everything into one folder, cameras are told apart by filename prefix: `A001C001.mov` → **A**,
  `B001C001.mov` → **B**, `IMG_1234.MOV` → **IMG**, `GX010042.MP4` → **GX**, `ZOOM0001.WAV` → **ZOOM**.
- Every clip needs **audio**. Even a poor scratch track from a camera mic is enough. Clips without sound can't
  be synced and are skipped with a message.

## 2. Add media

Any of these work:

- drag files or folders onto the window;
- **File › Add Media…** (⌘O);
- in Finder, right-click files › **Open With › Clapsync**.

The sidebar lists every file under its camera with a thumbnail and its details:

`23.976 fps · 1920×1080 · stereo · 4:12`

That line is worth a glance. It shows the exact frame rate and how the audio is laid out, which decides how
the clip goes into Premiere.

To remove files, select them and press Delete, or right-click › **Remove**. **File › Clear All** (⌘⇧⌫)
starts over.

## 3. Sync

Press **Sync** (⌘R). The status bar shows two stages:

1. **Reading audio**: each file's sound is decoded (four at a time). This happens once per file; syncing
   again later is much faster.
2. **Matching waveforms**: every recording is compared with every clip, and cameras with each other.

Press **Cancel** (⌘.) at any time.

### Reading the timeline

- **Rows** are cameras and recorders. A camera only gets a second row if two of its clips overlap in time,
  which is rare.
- **Coloured clips** are synced. The colour and the number on the ruler show the **sync group**: a set of
  clips that overlap each other, usually one scene or one continuous stretch of recording.
- **Grey dashed clips** didn't match anything. They sit at the end of their camera's track.
- Groups are laid out left to right in the order they were recorded, with a 2-second gap between them.
- **Hover a clip** for its details: start time in its group, which file it was matched to, the confidence
  score and the measured clock drift.
- Use the zoom slider in the status bar to go from the whole day down to frames.

### Warnings

Orange warnings below the timeline mean:

- **"… drifts N ms against … over N s"**: the two devices' clocks don't run at exactly the same speed, so sync
  is exact at the start of the overlap and slips by N ms by the end. Under about one frame (42 ms at 24 fps)
  you won't see it, which is why only larger drift is reported. For long interviews, re-sync later sections
  by hand in Premiere, or split the take.
- **"… also match each other N ms differently"**: the clips in a group don't all agree. Usually one weak
  match. Check that group before cutting.

## 4. Options (toolbar › sliders icon)

| Option | What it does |
|---|---|
| **Match strictness** (9–30, default 14) | How sure a match must be before it's accepted. Lower finds matches in very noisy or very short clips, but risks a wrong match. Unrelated audio scores about 7–9; real matches usually 20 or more. Press Sync again after changing it. |
| **Measure clock drift** | On by default. Turning it off saves a little time on very large shoots. |

## 5. Export to Premiere Pro

Press **Export XML** (⌘E). The export window shows:

**Frame rates in your clips**, e.g. `12 clips at 23.976 fps (NTSC)`, `3 clips at 30 fps`.
**Sequence frame rate** defaults to the most common rate. Check it. 23.976 and 24 are different rates, and
the XML says exactly which one is meant.

**Layout**
- *One timeline, one track per camera* (default). One sequence holding the whole shoot, like PluralEyes.
- *A separate sequence for each sync group*. Handy if each group is a separate scene you'll edit on its own.

**Audio**
- Camera audio is always brought in **as original**. A clip with one stereo stream (iPhone and most cameras)
  becomes one stereo clip on one audio track, linked to its video. It is never split onto two tracks.
- *Split 2-channel recorder files into two mono tracks*: use this when your recorder puts different mics on
  left and right (boom on one, lav on the other).
- *Disable camera audio in the sequence*: camera sound is kept but switched off, so you hear only the
  recorder.
- No crossfades or transitions are written.

**Unsynced clips**: tick *Include clips with no match* to keep them, at the end of their camera's track.

Press **Export…** and choose where to save. The default is next to your footage. The confirmation shows the
file's full path, with buttons to **Reveal in Finder**, **Copy Path** or **Open in Premiere Pro**.

### Track layout in Premiere

| Track | Contents |
|---|---|
| V1, V2, V3… | one per camera, in the same order as the sidebar |
| A1, A2, A3… | each camera's own audio, in the same order |
| last A tracks | recorders |

## 6. Import into Premiere Pro

1. *File › Import…* and choose the `.xml`.
2. Premiere adds a bin named after the XML, containing the sequence(s).
3. If Premiere asks for missing media, the footage was moved or renamed after export. Point it at the new
   location once and the rest relinks.

To make a multicam from the result: select the synced sequence's clips and use *Create Multi-Camera Source
Sequence* with **Sync Point: In Points**, or simply cut on the stacked tracks.

## 7. Troubleshooting

| Problem | What to do |
|---|---|
| A clip stays unsynced | Does it have audible sound recorded at the same time as another file? Lower **Match strictness** to 11–12 and sync again. Very short clips (a few seconds) are hard; anything over about 5 s of shared sound is usually fine. |
| A clip lands in the wrong place | Raise **Match strictness** to 18–20 and sync again, or remove the clip. Usually caused by music or a PA that repeats. |
| Too many "cameras" | Clapsync names cameras from folders. Put each camera's files in their own folder, or check the sidebar headings to see which folder was used. |
| A file is skipped with "no audio track" | The file has no sound. It can't be synced by waveform. |
| A file is skipped as unsupported | Install ffmpeg (`brew install ffmpeg`) and add it again. Blackmagic RAW and Canon RAW can't be read; sync their proxies instead. |
| Premiere says media is offline | The XML stores full file paths. If you moved the footage or are importing on another Mac, relink once in Premiere. |
| Lips slip late in a long take | Check the drift warning. Re-sync the later part by hand, or split the take. |
| Wrong frame rate in Premiere | Re-export and pick the rate in the export window. 23.976 ≠ 24. |

## Keyboard shortcuts

| Keys | Action |
|---|---|
| ⌘O | Add media |
| ⌘R | Sync |
| ⌘. | Cancel |
| ⌘E | Export Premiere XML |
| Delete | Remove selected clips |
| ⌘⇧⌫ | Clear all |
