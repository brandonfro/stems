# Stems

A Mac app that splits a song into stems. Open an audio file or record what the Mac is playing, pick how many stems,
and play, solo or drag out the results.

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

## How it works

- **Engine.** On first run the app builds a Python 3.12 environment with `uv` in
  `~/Library/Application Support/Stems/engine` (PyTorch, Demucs, DeFormer) and downloads each model the first time
  it is used, into `~/Library/Application Support/Stems/models`. DeFormer's checkpoints are checked against their
  published SHA-256.
- **DeFormer on a Mac.** The released forward pass holds all 12 stems in memory at once and was built for 80 GB
  GPUs. The engine runs the same weights one stem and a few frequency rows at a time, in half precision, in about
  9 GB.
- **Recording.** A Core Audio process tap (macOS 14.2 and later) records the system mix to a 24-bit WAV in
  `~/Music/Stems/Recordings`. No driver is installed; macOS asks once for permission.
- **Output.** 24-bit WAVs in `~/Music/Stems/<song>/<option>/`. Stems that came out silent are left out.
- **Projects.** Each split is saved as it finishes: a `project.json` sits beside the stems, and the start screen lists
  every split in `~/Music/Stems`. Click one to open it again without splitting.
- **Mixing.** A finished split opens as tracks: a waveform per stem with mute, solo and a fader, all live during playback.
  Click or drag on the tracks to move the playhead. The mix is saved in `project.json` as it changes and comes back
  when the project is reopened.
- **Menus.** Everything on screen is also in the File, Split and Mix menus.
- **Export to Logic.** Writes `<song>.fcpxml` beside the stems (every stem on its own track from zero, at its fader level)
  and opens it in Logic Pro, which imports Final Cut Pro XML as a new project.

## License

DeFormer's code and checkpoints are CC BY-NC 4.0 (Meta), so this app is for non-commercial use. Demucs is MIT.
