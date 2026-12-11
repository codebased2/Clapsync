# Premiere XML details

Clapsync writes **Final Cut Pro 7 XML** (`xmeml` version 4), the format Premiere Pro imports with
*File › Import*. This page lists exactly what goes into it and why, so you can trust it or debug it.

## Structure

```
xmeml
└── project  (named after the footage folder)
    └── children
        └── sequence "… Synced"     (or one sequence per sync group)
            ├── video: one track per camera
            └── audio: camera tracks first, then recorder tracks
```

## Frame rate

The rate is written exactly, with the `ntsc` flag:

| Rate | `<timebase>` | `<ntsc>` |
|---|---|---|
| 23.976 | 24 | TRUE |
| 24 | 24 | FALSE |
| 25 | 25 | FALSE |
| 29.97 | 30 | TRUE |
| 30 | 30 | FALSE |
| 59.94 | 60 | TRUE |

A wrong NTSC flag makes cuts drift by about 0.1% (almost a second over 14 minutes), so the export window
always shows the rates found and the one being written.

Each file also carries its own exact rate. Clip start times are rounded to the nearest sequence frame, so at
most half a frame of rounding is added to the sample-accurate sync.

## Audio: brought in as original

Audio tracks follow the file's real layout:

| Source file | What you get in Premiere |
|---|---|
| One **stereo** stream (iPhone `.MOV`, most cameras, stereo WAV) | **One stereo clip** on one stereo track, linked to its video. Never split onto A1/A2. |
| One **mono** stream | One mono clip on a mono track |
| **Several streams** (e.g. two mono streams) | One track per stream, in file order |
| A **multichannel** stream (4–8 ch poly WAV) | One mono track per channel |
| 2-channel recorder file, with *Split 2-channel recorder files* on | Two mono tracks, left and right |

Per audio clip, Clapsync writes what Premiere itself writes in its own XML exports:

- `premiereChannelType="stereo"` or `"mono"` on each audio `<clipitem>`;
- `premiereTrackType="Stereo"` or `"Mono"` on each audio `<track>`, with `currentExplodedTrackIndex="0"` and
  `totalExplodedTrackCount="1"`;
- `<sourcetrack>` with `<mediatype>audio</mediatype>` and the stream's `<trackindex>`;
- on the file: `<channelcount>` and `<layout>stereo</layout>` or `<layout>mono</layout>`;
- `<masterclipid>` on every clip, so the video and audio of one file are known to be one master clip;
- `<link>` entries tying each video clip to its audio clips (with `<groupindex>`), so they move together;
- the sequence's stereo output bus (`<outputs>`, two channel groups).

Without the channel-type tags, Premiere can quietly skip audio clips that sit on stereo tracks; early versions
of Clapsync had that bug.

## No crossfades

No `<transitionitem>` is written, anywhere. Premiere can't import audio crossfades from XML, and syncing
doesn't need them.

## File paths

Each file is referenced by its full path as a URL, `file://localhost/Volumes/Shoot/CamA/A001.mov`, with spaces
and special characters encoded. If you move footage or import on another Mac, Premiere asks to relink. Point it
at the new folder once and the rest follows.

## Sequence settings

- Frame size: the most common resolution among the video clips (with rotation applied).
- Audio: 48 kHz, stereo output.
- Timecode: starts at 00:00:00:00.

## Known limitations

- Clips' own source timecode isn't written into the XML. Placement is by sync position; Premiere still reads
  each file's real timecode.
- Clips at a different frame rate from the sequence are placed at the right time but not conformed.
- Older Premiere versions (CS6/CC 2013) had trouble when one XML mixes mono and stereo clips. Current versions
  handle it.

## Checking an export yourself

```bash
python3 - <<'EOF'
import xml.etree.ElementTree as ET, sys
root = ET.parse(sys.argv[1] if len(sys.argv) > 1 else "sync.xml").getroot()
for seq in root.iter("sequence"):
    print("Sequence:", seq.findtext("name"),
          "timebase", seq.findtext("rate/timebase"), "ntsc", seq.findtext("rate/ntsc"))
    for i, t in enumerate(seq.findall("media/video/track"), 1):
        print(f"  V{i}:", len(t.findall("clipitem")), "clips")
    for i, t in enumerate(seq.findall("media/audio/track"), 1):
        print(f"  A{i} ({t.get('premiereTrackType')}):", len(t.findall("clipitem")), "clips")
print("transitions:", len(list(root.iter("transitionitem"))))
EOF
```
