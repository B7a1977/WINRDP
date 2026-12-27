# Mawja – موجة

A native iPhone audio editor for voiceovers, podcasts and social video. Swift, SwiftUI,
AVAudioEngine and Accelerate; iOS 16+; Arabic (full RTL) and English. Everything runs on the
device: no account, network access, ads or watermark.

## Build

Requires macOS with Xcode 16 or newer. There is nothing to download; all dependencies are in the repository.

1. Open `Mawja.xcodeproj`.
2. Target **Mawja** → *Signing & Capabilities* → choose your team (a free Apple ID works) and, if
   needed, a unique bundle identifier.
3. Choose your iPhone and press Run.

The scheme runs the Release configuration on purpose: unoptimized DSP code is too slow for live preview.

### IPA without a Mac

`.github/workflows/mawja-ios.yml` builds on a macOS runner on every push that touches `Mawja/`, or
from *Actions → Mawja iOS → Run workflow*. Download the artifact **Mawja-unsigned-ipa** from the run,
unzip it and sign and install the IPA with a sideloading tool (AltStore, Sideloadly, …) or your own
certificate. The IPA is not signed, so iOS will not install it as it is.

### Tests

```sh
cd Packages/MawjaCore && swift test -c release -Xswiftc -enable-testing   # DSP, editing, export (macOS; core also on Linux)
xcodebuild test -project Mawja.xcodeproj -scheme Mawja -destination 'platform=iOS Simulator,name=<your simulator>'
python3 Tools/strings.py                                                  # translations complete?
```

`ruby Tools/generate_project.rb` (gem `xcodeproj`) rebuilds the project file from the folders;
`python3 Tools/make_icon.py` redraws the icon.

## Structure

| Path | Contents |
| --- | --- |
| `App/ViewModels` | `EditorModel` (editing, transport, recording, jobs), `LibraryModel`, `PlaybackClock` |
| `App/Views` | Editor, UIKit-backed timeline, tool panels, export |
| `Packages/MawjaCore/Sources/MawjaCore` | Portable engine: project model, DSP, renderer, analysis, WAV/MP3 writers |
| `Packages/MawjaCore/Sources/MawjaMedia` | AVFoundation layer: import, live playback, recorder, AAC/FLAC, audio session |
| `Packages/MawjaCore/Sources/C*` | RNNoise 0.1.1, LAME 3.100, lock-free ring buffer |

## How the audio works

- **One renderer.** Preview and export both pull from `ProjectRenderer`; a test checks that an exported
  WAV equals the preview. The only later steps are sample-rate conversion, dither and the codec.
- **Non-destructive.** Clips are windows onto assets. Imported audio files are copied untouched into the
  project; a 48 kHz float copy on disk is read in small chunks, so long recordings do not fill RAM.
- **Track chain:** RNNoise → hiss suppressor → hum notches → gate → pitch → formants → low cut →
  leveler → EQ → de-esser → compressor → saturation → robot / telephone → high cut → echo → reverb →
  stereo → gain → limiter. Latency is constant and compensated.
- **Noise reduction:** RNNoise (neural) removes fan, air-conditioning and room noise; a spectral
  suppressor behind it handles flat hiss, which RNNoise's model mostly lets through.
- **Studio Enhance** measures speech and noise level, spectrum, sibilance, hum and loudness, and
  derives the chain settings from them.
- **Crash safety:** projects are saved atomically with a backup; recordings are headerless PCM plus a
  journal, so an interrupted take is recovered when the project is next opened.

## Known limits

- The engine works at 48 kHz. 96 kHz export is a clean conversion and contains nothing above 24 kHz.
- AAC and MP3 are offered at 44.1 and 48 kHz only; 320 kbps AAC needs stereo.
- Decoded audio takes about 0.7 GB (mono) or 1.4 GB (stereo) per hour on disk while a project exists.
- Filters belong to a track. Put a clip on its own track to give it a different filter.

## Third-party code

- **RNNoise** 0.1.1, Xiph.Org and contributors, BSD 3-Clause (`Sources/CRNNoise/COPYING`), unmodified.
- **LAME** 3.100, LGPL 2 (`Sources/CLame/COPYING`), unmodified apart from a hand-written `config.h`.
  Its full source and this project are here, so the app can be rebuilt with a changed LAME. Check the
  LGPL's terms before distributing through the App Store.
