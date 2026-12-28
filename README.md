<img src="docs/icon.png" width="128" alt="Stems icon">

# Stems

A Mac app (macOS 27) that splits a song into stems. Open an audio file or record what the Mac is playing, pick how many stems,
and play, solo or drag out the results.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/mixer-dark.png">
  <img src="docs/mixer.png" alt="A song split into 12 stems, each on its own track with mute, solo and a fader">
</picture>

| Choosing how many stems | First start |
|---|---|
| ![The options, each with the time it will take](docs/options.png) | ![The welcome screen downloading the engine](docs/setup.png) |

| Path | What |
|---|---|
| `app` | The SwiftUI app. `cd app && xcodegen generate`, then open `Stems.xcodeproj`. |
| `engine/stems_engine.py` | Does the separating. The app runs it as a helper and reads its progress. |

## Options and how long they take

| Option | Model | Time for each minute of audio (M3, 16 GB) |
|---|---|---|
| 4 stems | Demucs `htdemucs` | about 6 seconds |
| 6 stems | Demucs `htdemucs_6s` | about 6 seconds |
| 12 stems | DeFormer-S, windows overlap 10% | about 16 minutes |
| 12 stems, smoother | DeFormer-S, windows overlap 50% | about 30 minutes (not run; twice the windows) |
| 12 stems, best | DeFormer-M, windows overlap 50% | about 55 minutes (from one window) |

The app shows an estimate for the open song beside each option: the song's length times the speed measured on this
Mac the last time that option ran (the table's figure before then).

"12 stems, best" is slow because of arithmetic, not memory: each 4-second window takes about 170 trillion operations,
an M3 manages 2 to 3 trillion a second at best, and the 50% overlap does every second of the song twice. A fanless Mac also
slows by about a quarter once it is warm.

## How it works

- **First start.** A welcome screen downloads the engine and the models you pick, with a progress bar for each. File,
  Models… brings it back. A model left out is downloaded the first time it is used.
- **Engine.** A Python 3.12 environment built with `uv` in `~/Library/Application Support/Stems/engine` (PyTorch, Demucs,
  DeFormer). Models go in `~/Library/Application Support/Stems/models` and are checked against their published SHA-256.
- **DeFormer on a Mac.** The released forward pass holds all 12 stems in memory at once: about 17 GB in half precision
  (counted, not run), or 94 GB where attention is not memory-efficient. The engine runs the same weights one stem and a few frequency rows at a time, in half precision, in about
  9 GB.
- **Recording.** A Core Audio process tap records the system mix to a 24-bit WAV in
  `~/Music/Stems/Recordings`. No driver is installed; macOS asks once for permission.
- **Output.** 24-bit WAVs in `~/Music/Stems/<song>/<option>/`. Stems that came out silent are left out.
- **Projects.** Each split is saved as it finishes: a `project.json` sits beside the stems, and the sidebar lists
  every split in `~/Music/Stems`. Click one to open it again without splitting.
- **Mixing.** A finished split opens as tracks: a waveform per stem with mute, solo and a fader, all live during playback.
  Click or drag on the tracks to move the playhead. The mix is saved in `project.json` as it changes and comes back
  when the project is reopened.
- **Menus.** Everything on screen is also in the File, Split and Mix menus.
- **Keys.** Space plays and pauses, Return goes back to the beginning, as in Logic.
- **Bounce (⌘B).** Mixes the selected tracks at their fader levels into one 24-bit WAV or 320 kbps MP3. Click a track's
  name to select it, with ⌘ or ⇧ for more. Selected tracks are bounced even when muted; with none selected, the bounce is
  what you hear. A mix that would clip is turned down.
- **Export Stems (⇧⌘E).** Copies the selected stems, or all of them, into a new folder in the place you choose. These are
  the stems as split, without the faders.
- **Export to Logic.** Writes a `.fcpxml` where you choose (every stem on its own track from zero, at its fader level)
  and opens it in Logic Pro, which imports Final Cut Pro XML as a new project.

## License

DeFormer's code and checkpoints are CC BY-NC 4.0 (Meta), so this app is for non-commercial use. Demucs is MIT.
