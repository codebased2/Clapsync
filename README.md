<p align="center"><img src="docs/icon.png" width="128" alt="Clapsync icon"></p>

<h1 align="center">Clapsync</h1>

<p align="center">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-blue.svg" alt="MIT License"></a>
  <img src="https://img.shields.io/badge/macOS-13%2B-black?logo=apple" alt="macOS 13+">
  <img src="https://img.shields.io/badge/Swift-SwiftUI-F05138?logo=swift&logoColor=white" alt="Swift / SwiftUI">
  <img src="https://img.shields.io/badge/exports-Premiere%20Pro%20XML-9999FF" alt="Premiere Pro XML">
</p>

<p align="center"><b>Sync your cameras and audio recorders by their sound, then send a ready-made timeline to Premiere Pro.</b><br>
A free, native macOS app that does the job PluralEyes used to do.</p>

<p align="center"><img src="docs/media/sync-timeline.gif" width="860" alt="Animation: camera clips scattered across four tracks slide into place beside the recorder's waveform and turn coloured once synced"></p>

---

## What it does

You shot on several cameras and recorded clean sound on a separate recorder. No timecode, maybe no slate.
Drop the whole shoot on Clapsync, press **Sync**, and it:

1. listens to every clip and recording and finds where they overlap, to a fraction of a frame;
2. puts each camera on its own track, all clips lined up in time, recorder audio underneath;
3. writes a **Premiere Pro XML** you import with *File › Import*. You get one synced sequence, ready to cut
   or turn into a multicam.

Everything runs on your Mac. No account, no internet, no subscription, no plug-in panel.

## See it work

> The animations below are illustrations of what Clapsync does, drawn to match the app.

### 1 · Drop in the shoot, press Sync

Every clip lands on its camera's track at the exact moment it was recorded (the animation at the top). The
recorder's clean audio sits underneath, and the waveforms line up peak for peak. Export, and Premiere opens
the same layout: one video track per camera, camera audio as original stereo, recorder tracks below.

### 2 · How a match is found

Clapsync slides each camera's sound along the recorder and scores every possible offset. Real overlap shows up
as one sharp spike far above everything else. That spike gives the offset to the sample, and its height is
the confidence. A quiet, tinny on-camera mic still matches a clean lav, because only timing counts, not
loudness or tone.

<p align="center"><img src="docs/media/how-matching.gif" width="760" alt="A camera waveform scanning across a recorder waveform while a match-score graph spikes at the correct offset"></p>

### 3 · Wrong matches are refused

At a gig, wedding or show, the same song plays more than once, and sound alone can match the wrong moment.
Clapsync checks every match against the clips' own recording times and refuses the impossible ones: a camera
overlapping itself, or Day 2 footage landing on Day 1. Every refusal is listed with its reason.

<p align="center"><img src="docs/media/safeguard.gif" width="760" alt="A Day 2 clip tries to snap onto the same song on Day 1, is refused because it was recorded 24 hours later, and syncs with Day 2's recorder instead"></p>

## Why it exists

PluralEyes was the standard tool for waveform sync for over a decade. Maxon put it into *limited maintenance
mode* on 1 February 2023, and new releases, perpetual licences and support have since ended. Recent macOS and
Premiere versions keep breaking the copies people still have. The sync built into editing apps works for a
camera and its recorder, but it struggles with a full day of footage across many cameras that start and stop
at different times. That is the job Clapsync is built for.

## Programs it replaces or works with

| Program | Relationship |
|---|---|
| **PluralEyes 3 / 4 / 2023** (Red Giant, Maxon) | **Replaces it.** Same idea: drop footage in, sync by waveform, export a timeline. Discontinued; Clapsync is a free, maintained replacement. |
| **DualEyes** (Red Giant) | **Replaces it** for syncing a camera to a separate recorder. |
| **Premiere Pro › Synchronize / Merge Clips / Multi-Camera Source Sequence** | **Does the syncing before Premiere.** Syncs a whole shoot, all cameras and recorders at once, including clips that only overlap each other. Premiere then just imports the result. |
| **DaVinci Resolve auto-sync**, **Final Cut Pro synchronized clips** | **Alternative** for people who'd rather sync outside the editor, or across many cameras in one pass. |
| **Syncaila**, **CamHeard**, **KlikSync**, **TicTacSync** and other paid waveform-sync apps | **Free alternative** with the same core job. |
| **Tentacle Sync Studio** and other timecode tools | **Different method.** Those read timecode; Clapsync needs no timecode, only sound. They can be used together. |
| **Adobe Premiere Pro** | **Works with it.** Main target: the exported XML imports directly. |
| **DaVinci Resolve** and other apps that import **Final Cut Pro 7 XML** | **Should work.** The XML is standard FCP7 *xmeml*, but only Premiere has been tested so far. |
| **Final Cut Pro (X/11)** | **Indirect.** FCP uses FCPXML, not FCP7 XML. Convert with a tool such as 7toX. |
| **[Align](https://github.com/FedyaLight/align)** (open source, GPL-3.0) | **Related project.** A cross-platform sync app with more export formats (FCPXML, AAF, OTIO) and timecode support. Clapsync's Premiere audio layout follows what Align documents and tests. |
| **Avid Media Composer** | **Not supported.** It doesn't import FCP7 XML. |
| **ffmpeg** (optional) | **Used if installed.** Only for formats macOS can't open itself, such as AVCHD `.MTS`. |

## Features

**Getting footage in**
- Drag and drop files, folders or whole card dumps; folders are searched recursively and hidden files skipped.
- *Add Media…* (⌘O), or *Open With › Clapsync* from Finder.
- Reads anything macOS can play (MOV, MP4, M4V, MXF where supported, WAV/BWF, AIFF, M4A, MP3, CAF…). Uses
  ffmpeg, if installed, for the rest (AVCHD `.MTS`/`.M2TS`, MKV, WebM…).
- Every clip shows a thumbnail, exact frame rate, resolution (rotated phone clips handled), audio layout
  (mono / stereo / multichannel / several streams) and length.

**Knows which camera shot what**
- Each file is assigned to a camera from its folder: `CamA/`, `B-Cam/`, `Sound/`…
- Card folders that say nothing are skipped (`DCIM`, `100CANON`, `PRIVATE/M4ROOT/CLIP`, `XDROOT`, `AVCHD`…), so
  `Day1/CamA/DCIM/100CANON/MVI_0001.MOV` belongs to **CamA**.
- If everything sits in one folder, the filename prefix is used: `A001C003` → A, `IMG_` → IMG, `GX01` → GX,
  `ZOOM0001` → ZOOM.
- The sidebar groups clips by camera; one camera = one track on the timeline and in Premiere.

**Syncing**
- Matches every recorder against every clip, and cameras against each other, so a B-camera that never overlaps
  the recorder still syncs through camera A.
- Sample-accurate matching (band-limited GCC-PHAT cross-correlation, sub-sample peak refinement). Placement is
  exact to about a millisecond before rounding to frames.
- Robust to different microphones, levels, EQ and background noise. A camera's tinny scratch track matches a
  clean lav recording.
- Rejects false matches caused by steady hum, air conditioning or electrical noise.
- Long takes with drifting clocks still lock: if a whole-clip match fails, it retries on 90-second sections.
- **Clock-drift measurement**: warns when a camera runs fast or slow by more than one frame over a take, with
  the amount in ms.
- Consistency check: if two clips match each other differently from how the group placed them, the group is
  flagged.
- Groups (separate scenes or takes) are ordered by recording time from the file metadata.
- **Rejects impossible matches**, the classic multicam-show failure. Live music or a PA often plays the
  same sound more than once, so audio alone can match the wrong moment. Clapsync refuses a match if it would:
  make one camera overlap itself; contradict that camera's recording times by more than 5 minutes; or put
  clips recorded on different days together (more than 13 hours apart by their file metadata). A match whose
  audio fits two different moments almost equally well is treated as ambiguous and ignored. Every refused
  match is listed, with the reason.
- A match-strictness slider for noisy or very short clips (default 14; unrelated audio scores about 7–9).
- Clips that match nothing are never guessed: they go to the end of their camera's track, marked as unsynced.
- **Sync cache, like PluralEyes' sync files.** Each media folder gets a `ClapsyncTemp` folder with a small
  `.clap` analysis file per clip (about 28 MB per hour of media) and the saved match results. Syncing again,
  after a crash or after adding one more clip, skips everything already done; a re-sync of an unchanged
  shoot is close to instant. The cache moves with the footage, ignores clips that changed, falls back to
  `~/Library/Caches/Clapsync` on read-only cards, and can be deleted from Options.
- Uses every CPU core; reads four files at once; can be cancelled at any time (⌘.).

**Seeing the result**
- Timeline with one track per camera and recorder, waveforms drawn on every clip, sync-group numbers on the
  ruler, and zoom from the whole day down to single frames.
- Hover any clip for its start time, which clip it was matched to, the match confidence and the drift.
- Drift and consistency warnings are listed under the timeline.
- A coloured group badge beside each clip in the sidebar.
- Right-click a clip to reveal it in Finder or remove it; Delete removes the selection.

**Exporting to Premiere Pro (⌘E)**
- Shows the frame rates found in your clips before anything is written, so you can confirm or change the
  sequence rate. 23.976 and 24 are never confused: 23.976 is written as timebase 24 with NTSC on, 24 as
  timebase 24 with NTSC off.
- Warns about mixed frame rates.
- Layout: **one timeline with one track per camera** (PluralEyes style), or **one sequence per sync group**.
- **Camera audio comes in as original.** A single stereo stream (iPhone `.MOV` and most cameras) stays one
  stereo clip on one stereo track, linked to its video. Stereo is written the way Premiere's own XML writes
  it, so it imports reliably. Mono and multichannel files get one track per channel, with every channel
  audible.
- Clips at other frame rates (a 25p camera in a 23.976 project) keep their correct length and position.
- Option to split 2-channel recorder files into two mono tracks (boom on one channel, lav on the other).
- Option to disable camera audio in the sequence.
- **No crossfades or transitions** are written; Premiere can't import audio crossfades from XML.
- Option to include or leave out the clips that didn't match.
- Saves next to your footage by default. Then shows the full path, with **Reveal in Finder**, **Copy Path**
  and **Open in Premiere Pro** buttons.

## Requirements

- A Mac with macOS 13 Ventura or later (Apple Silicon or Intel).
- Apple's free **Command Line Tools**, to build the app once. macOS offers to install them the first time.
- Optional: `brew install ffmpeg` for AVCHD and other formats macOS can't read.

## Install

There's no signed download yet. You build it on your own Mac, which takes about a minute:

```bash
git clone https://github.com/codebased2/clapsync.git
cd clapsync
./build.sh            # or double-click build.command in Finder
```

`Clapsync.app` appears in the folder and opens. Drag it to Applications. Because you built it yourself,
macOS doesn't show an "unidentified developer" warning.

## Quick start

1. Drop your shoot folder (cameras and recorder) on the Clapsync window.
2. Press **Sync** (⌘R).
3. Check the timeline: one track per camera, clips lined up.
4. Press **Export XML** (⌘E), confirm the frame rate, save.
5. In Premiere Pro: *File › Import…* and choose the XML.

The [User Guide](docs/user-guide.md) covers every option and what to do when something doesn't sync.

## Documentation

- [User Guide](docs/user-guide.md): step by step, options, Premiere import, troubleshooting
- [How it works](docs/how-it-works.md): the sync algorithm in plain terms
- [Premiere XML details](docs/premiere-xml.md): exactly what is written and why
- [Building and testing](docs/building.md): build options, test footage, engine tests

## Limitations

Known gaps, so nothing surprises you:

- **Drift is reported, not corrected.** PluralEyes 3.5+ could stretch drifting clips. Clapsync tells you how
  much and where, but doesn't change clip speed.
- **No timecode sync.** It uses sound only. Clips without audio can't be placed.
- **Mixed frame rates** are placed correctly in time but not conformed.
- **Source timecode isn't carried into the XML.** Clips are placed by sync position, and Premiere still reads
  each file's real timecode.
- No saving of a Clapsync session (the sync cache makes re-syncing fast instead), and no manual nudging of
  clips in the app yet.
- The recording-time safeguards rely on file metadata. If a camera writes no recording date, only the
  "camera can't overlap itself" check protects its clips.
- The match-strictness default was tuned on test material. Check the result on your first real shoot.
- macOS only.

## Privacy

Clapsync never connects to the internet. It reads your media files and writes only two things: the XML you
save, and its `ClapsyncTemp` cache folders beside the footage (safe to delete at any time).

## License

Clapsync is free and open source under the [MIT License](LICENSE). Use it, change it, share it, including
commercially; just keep the copyright notice.
