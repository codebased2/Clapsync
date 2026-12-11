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

Audio follows the source file's real layout:

| Source file | What you get in Premiere |
|---|---|
| One **stereo** stream (iPhone `.MOV`, most cameras, stereo WAV) | **One stereo clip** on one stereo track, linked to its video |
| One **mono** stream | One mono clip on a mono track |
| A **multichannel** stream or several streams (poly WAV, 4-ch camera) | One mono track per channel |
| 2-channel recorder file, with *Split 2-channel recorder files* on | Two mono tracks, left and right |

### How stereo is written

Premiere's own FCP7 XML describes a stereo track as an **exploded pair**, and Clapsync writes it the same
way (*Stereo audio: Premiere native*, the default):

```xml
<sequence id="sequence-1" explodedTracks="true">
  …
  <track premiereTrackType="Stereo" currentExplodedTrackIndex="0" totalExplodedTrackCount="2">
    <clipitem id="clipitem-2" premiereChannelType="stereo">
      … <sourcetrack><mediatype>audio</mediatype><trackindex>1</trackindex></sourcetrack>
    </clipitem>
    <enabled>TRUE</enabled><locked>FALSE</locked>
    <outputchannelindex>1</outputchannelindex>
  </track>
  <track premiereTrackType="Stereo" currentExplodedTrackIndex="1" totalExplodedTrackCount="2">
    <clipitem id="clipitem-3" premiereChannelType="stereo">
      … <sourcetrack><mediatype>audio</mediatype><trackindex>2</trackindex></sourcetrack>
    </clipitem>
    …
    <outputchannelindex>2</outputchannelindex>
  </track>
```

The two `<track>` elements are the left and right halves of **one** stereo track: Premiere joins them on
import, so the timeline shows a single stereo track with a single stereo clip, linked to its video. It is not
split onto two tracks.

Early Clapsync builds wrote a stereo clip as one `<track>` without the exploded pair, and Premiere imported
those sequences with no audio. The older single-track form is still available as *Stereo audio: Single
track* in the export window, in case a particular Premiere version prefers it.

### Other audio details

- Each audio `<clipitem>` has a `<sourcetrack>` naming the file channel it plays, a `<masterclipid>`, and
  `<link>`s (with `<groupindex>`) to its video and to the other half of its stereo pair.
- A stereo file is described as one `<audio>` with `<channelcount>2</channelcount>`. A mono or
  multichannel file lists **each channel as its own mono `<audio>`** with
  `<audiochannel><sourcechannel>n</sourcechannel></audiochannel>`; otherwise Premiere plays only the first
  channel.
- The sequence has a two-channel stereo output bus (`<outputs>`).

## Clips at other frame rates

A clip's `<in>`, `<out>` and `<duration>` count frames **at the clip's own rate** (its `<rate>`), while
`<start>` and `<end>` count sequence frames. A 25p clip in a 23.976 sequence keeps its full length and
correct position.

## Timecode

Video files carry a `<timecode>` at their own rate. Audio-only files carry none, so Premiere reads the
recorder's real (BWF) timecode itself.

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
- Clips at a different frame rate from the sequence play at their own rate in it (Premiere's usual
  behaviour); they aren't conformed.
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

## Credits

The exploded-stereo layout, per-channel `<audio>` descriptions and clip-rate frame counting follow what
Premiere Pro writes itself, as documented and tested by
[Align](https://github.com/FedyaLight/align) (GPL-3.0), an open-source audio/video sync app. Clapsync's
writer is its own code.
