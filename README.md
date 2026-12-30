<img src="docs/icon.png" width="128" alt="Stems icon">

# Stems

A Mac app (macOS 27) that splits a song into stems. Open an audio file or record what the Mac is playing, pick how many stems,
and play, solo or drag out the results.

![A song split into 12 stems, each on its own track with mute, solo and a fader, with a loop set above them](docs/mixer.png)

| Choosing the stems and the smoothness | First start |
|---|---|
| ![A slider from quick to smooth, with the model above it and the time it will take below](docs/options.png) | ![The welcome screen downloading the engine](docs/setup.png) |

| Path | What |
|---|---|
| `app` | The SwiftUI app. `cd app && xcodegen generate`, then open `Stems.xcodeproj`. |
| `engine/stems_engine.py` | Does the separating. The app runs it as a helper and reads its progress. |

## Options and how long they take

| Option | Model | Each minute of audio, M3 with 16 GB | Each minute of audio, M2 Max with 64 GB |
|---|---|---|---|
| 4 stems | Demucs `htdemucs` | about 6 seconds | 2.6 seconds |
| 6 stems | Demucs `htdemucs_6s` | about 6 seconds | 2.8 seconds |
| 12 stems | DeFormer-S, windows overlap 10% | about 12 minutes | 1 minute 58 |
| 12 stems, best | DeFormer-M, windows overlap 50% | about 43 minutes (estimated) | 9 minutes 49 |

The M2 Max figures (30 GPU cores) are medians of three splits of a 3:21 song, start to finish. The 12-stem runs were within 0.3%
of each other. The M3's 12-stem figure is from one run that was stopped near its end, with memory short.

Before a split, a slider sets how much the windows overlap, from 10% to 80%, and the ∞ button goes to 90%. More overlap means
each moment is split more times and the results blended, so joins are smoother. The time goes with it: 50% takes twice as long
as none, 80% five times, 90% ten times. The gain from each extra pass gets smaller. The bolt goes to the quickest setting, the
arrow back to the option's own (25% for Demucs, and as in the table for DeFormer). Each option remembers its setting. A split
made at another overlap than the option's own has it in its name, so it doesn't replace the first.

**Normalize** brings the song's loudest moment to -1 dBFS before splitting, so a quiet recording gives louder stems. The stems keep
their balance: if one would peak above that, all of them are turned down alike. It is off until you check it, and then stays on.

The app shows an estimate for the open song under the slider: the song's length times the speed measured on this
Mac the last time that option ran (the table's figure before then), adjusted for the overlap.

"12 stems, best" is slow because of arithmetic, not memory: each 4-second window takes about 170 trillion operations,
an M3 manages 2 to 3 trillion a second at best, and the 50% overlap does every second of the song twice. A fanless Mac also
slows by about a quarter once it is warm.

## The `stems` command

Everything the window does, from Terminal or a script. It is the app's own program started without a window
(`app/Stems/CLI.swift`), so it has the same projects, engine and models. Put it on your path once:

```
/Applications/Stems.app/Contents/Resources/stems install
```

```
stems split song.wav --stems 12 --overlap 50 --normalize
stems record --seconds 60 --split
stems mix "my song" --mute bass --volume drums=80 --loop 0:08-0:14
stems play "my song"
stems bounce "my song" mix.mp3 --stems drums,bass
stems save "my song" ~/Desktop/song.stem
```

`stems help` lists the rest. A split is 6 stems at the option's own overlap unless told otherwise, whatever the app was last set
to. Results go to standard output and progress to standard error, `--json` gives JSON, and nothing is replaced without
`--force`. If the app has the project open, it shows the change at once.

It isn't written in Rust because that wouldn't make it faster. Splitting a 3:21 song into 6 stems took 17.0 seconds on an M3, and
15.6 of those were the model at work, which would be the same work from any language. With 12 stems it is hours of model and the
same second or so of the rest.

## Putting it on another Mac

`./package.sh "Bobbi Humphrey - My Little Girl"` builds `dist/Stems <version>.zip`, with the projects you name inside: they
appear in the other Mac's library when Stems first opens there. That Mac needs Apple silicon and macOS 27. `uv` comes with the
app, and nothing else has to be installed.

The app is signed for development and not notarized, so macOS stops it the first time if it arrived by AirDrop or a download.
Open it once, then allow it in System Settings, Privacy & Security, Open Anyway. Copied over file sharing or from a disk, it
usually just opens.

## How it works

- **First start.** A welcome screen downloads the engine and the models you pick, with a progress bar for each. File,
  Models… brings it back. A model left out is downloaded the first time it is used.
- **Engine.** A Python 3.12 environment built with `uv` in `~/Library/Application Support/Stems/engine` (PyTorch, Demucs,
  DeFormer). Models go in `~/Library/Application Support/Stems/models` and are checked against their published SHA-256.
- **DeFormer on a Mac.** The released forward pass holds all 12 stems in memory at once: about 17 GB in half precision
  (counted, not run), or 94 GB where attention is not memory-efficient. The engine runs the same weights one stem and a few frequency rows at a time, in half precision, in about
  9 GB (20 GB on a Mac with 48 GB or more).
- **Using the whole Mac.** For 12 stems, a Metal kernel prepares the attention in one pass. With 48 GB of memory or more, the
  Neural Engine also takes part of the model's work while the GPU does the rest, and the CPU splits whole windows of its own.
  Together that made 12 stems 1.6 times as fast on an M2 Max; an M3 with 16 GB, which gets only the kernel, gained about 1.3
  times. The stems differ from the older engine's by at least 65 dB below the mix. Demucs is unchanged. The Neural Engine's
  models are made on the first split and kept in `models/neural`. An engine set up before 0.13 lacks the tools for that and
  does without the Neural Engine.
- **Recording.** A Core Audio process tap records the system mix to a 24-bit WAV in
  `~/Music/Stems/Recordings`. No driver is installed; macOS asks once for permission.
- **Output.** 24-bit WAVs in `~/Music/Stems/<song>/<option>/`. Stems that came out silent are left out.
- **Projects.** Each split is saved as it finishes: a `project.json` sits beside the stems, and the sidebar lists
  every split in `~/Music/Stems`. Click one to open it again without splitting.
- **Saving (⌘S).** Puts the project in a `.stem` file where you choose: the stems, the mix, the loop and how it was made. From
  then on you are working in that file, and changes are kept as you make them. ⇧⌘S saves another copy. Double-click a `.stem`
  to open it, on any Mac with Stems 0.9 or later. The split in `~/Music/Stems` stays as it was, and the sidebar lists both.
  A `.stem` is a folder that Finder shows as one file, as Logic's projects are, so zip it before sending it anywhere that
  doesn't take folders. The original song isn't inside, only its stems.
- **Mixing.** A finished split opens as tracks: a waveform per stem with mute, solo and a fader, all live during playback.
  Click or drag on the tracks to move the playhead. The mix is saved in `project.json` as it changes and comes back
  when the project is reopened.
- **How it was made.** Each project notes its model and overlap, as in "DeFormer-M, 50% overlap": in the sidebar, under the
  song's name, and as `made` in `project.json`.
- **Loop.** Drag along the strip above the times to set one. Drag its ends or its middle to change it, and click it to turn it
  on or off, or press C. Playback starts from the loop, goes round without a gap, and Return goes back to its start. The loop
  is saved with the project. An end dragged near the playhead snaps to it.
- **Zoom and scroll.** Pinch to zoom around the pointer and swipe sideways to scroll. With a mouse, hold Option and scroll to
  zoom, or Shift to go sideways. ⌘→ and ⌘← zoom, and Z goes between the loop and the whole song. The view follows the playhead
  until you scroll away from it.
- **Menus.** Everything on screen is also in the File, Split and Mix menus.
- **Keys.** As in Logic: Space plays and pauses, Return goes back to the beginning, C is the loop, comma and period go back and
  forward 10 seconds, Z and ⌘→ ⌘← zoom.
- **Bounce (⌘B).** Mixes the selected tracks at their fader levels into one 24-bit WAV or 320 kbps MP3. Click a track's
  name to select it, with ⌘ or ⇧ for more. Selected tracks are bounced even when muted; with none selected, the bounce is
  what you hear. A mix that would clip is turned down.
- **Export Stems (⇧⌘E).** Copies the selected stems, or all of them, into a new folder in the place you choose. These are
  the stems as split, without the faders.
- **Export to Logic.** Writes a `.fcpxml` where you choose (every stem on its own track from zero, at its fader level)
  and opens it in Logic Pro, which imports Final Cut Pro XML as a new project.

## License

DeFormer's code and checkpoints are CC BY-NC 4.0 (Meta), so this app is for non-commercial use. Demucs is MIT.
