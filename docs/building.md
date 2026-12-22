# Building and testing

## Build the app

Requirements: macOS 13 or later, Apple's Command Line Tools (`xcode-select --install`). Xcode itself isn't
needed.

```bash
./build.sh                 # builds Clapsync.app in this folder and opens it
./build.sh ~/Applications  # or build straight into another folder
```

Or double-click `build.command` in Finder. The script:

1. checks for the Swift compiler and offers to install the Command Line Tools if it's missing;
2. compiles `Sources/*.swift` for your Mac's chip (`arm64` or `x86_64`) with optimisation on;
3. assembles `Clapsync.app` with `Resources/Info.plist` and the icon;
4. signs it ad hoc so macOS runs it, then opens it.

Output is also saved to `build.log`.

## Project layout

```
Sources/
  ClapsyncApp.swift   app entry point, menus, keyboard shortcuts, Finder "Open With"
  AppState.swift      app logic: adding media, syncing, timeline layout, export
  Views.swift         SwiftUI interface: timeline, clip list, options, export windows
  Engine.swift        sync engine: FFT, search, end-to-end check, drift, grouping (no UI, portable)
  Cache.swift         ClapsyncTemp sync cache: .clap analysis files and matches.json
  MediaIO.swift       reading files with AVFoundation; ffmpeg fallback
  Model.swift         media info, frame rates, camera naming from folders and filenames
  Demo.swift          self-test used by the automatic build
  XMLExport.swift     Premiere / FCP7 XML writer
Resources/            Info.plist, AppIcon.icns
Tests/main.swift   command-line test of the engine on raw audio
tools/make_test_footage.py  makes a test shoot with known offsets
docs/                 documentation
```

## Test footage with known answers

```bash
python3 -m pip install numpy      # ffmpeg also needed: brew install ffmpeg
python3 tools/make_test_footage.py "Sample Shoot"
```

That creates a 4-minute stereo recorder file and four camera clips at 23.976 fps:

| File | Truth |
|---|---|
| `ZOOM0001.wav` | recorder, the reference (0 s) |
| `IMG_A.MOV` | starts 37.3 s in, low-passed and quieter (phone-like), one stereo stream |
| `IMG_B.MOV` | starts 60.0 s in, mono |
| `IMG_D_drift.MOV` | starts 120.0 s in, clock runs 90 ppm fast (≈ 9 ms over 100 s) |
| `IMG_C_unrelated.MOV` | different audio, must stay unsynced |

Drop the folder on Clapsync and check the results against the table.

## Engine test without the app

`Engine.swift` and `Cache.swift` only need Foundation (and Accelerate on macOS; elsewhere it falls back to a plain FFT), so it
can be tested from the command line, even on Linux:

```bash
mkdir -p raw
for f in "Sample Shoot"/*; do
  b=$(basename "$f"); suf=""; [[ $b == *.wav ]] && suf=".rec"
  ffmpeg -v error -y -i "$f" -vn -ac 1 -ar 4000 -f f32le "raw/$b$suf.f32"
done
swiftc -O Sources/Engine.swift Sources/Cache.swift Tests/main.swift -o enginetest
./enginetest raw/*.f32
```

Expected output: the three cameras placed at 37.300, 60.000 and ≈120.005 s, and the
unrelated clip listed as unsynced.

## Automatic Mac build

Every push is compiled on a Mac by GitHub (`.github/workflows/build.yml`). The built app then opens a test shoot with
known positions (`tools/make_demo_shoot.py`), syncs it, films its own window and exports the XML. The build fails if a
clip lands more than 20 ms off, or if the unrelated clip gets synced. The film and the result are attached to the
run as `demo`.
