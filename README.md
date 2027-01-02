<img src="docs/icon.png" width="128" alt="Stems icon">

# Stems

A Mac app (macOS 27) that splits a song into stems. Open an audio file or record what the Mac is playing, pick how many stems,
and play, solo, clean up or drag out the results, or write any track out as MIDI. It runs on your Mac and works offline.

![A song split into 12 stems, each on its own track with mute, solo and a fader, with a loop set above them](docs/mixer.png)

| Choosing the stems and the smoothness | Cleaning up |
|---|---|
| ![A slider from quick to smooth, with the model above it and the time it will take below](docs/options.png) | ![The Clean Up panel beside four cleaned tracks](docs/cleanup.png) |

## Installing

```
brew trust brandonfro/tap
brew install brandonfro/tap/stems
```

Homebrew builds Stems from this source on your Mac (Apple silicon, macOS 27, Xcode). It takes several minutes and downloads a
few gigabytes of models from their makers. When it is done, `brew` says where the app is and how to link it into Applications.
MIDI needs one more download afterwards: see [MIDI](#midi).

To build it by hand, with [uv](https://docs.astral.sh/uv/) and [XcodeGen](https://github.com/yonaskolb/XcodeGen) installed:

```
git clone https://github.com/brandonfro/stems.git
cd stems
./prepare.sh                  # gathers the cleaner, the engine and the models: a few gigabytes
cd app
xcodegen generate             # after putting your own development team in project.yml
xcodebuild -project Stems.xcodeproj -scheme Stems -configuration Release -allowProvisioningUpdates build
```

| Path | What |
|---|---|
| `prepare.sh` | Gathers what goes inside the app: the cleaner, the engine and the models (1.8 GB, in `app/Bundled`). Run it once before building. |
| `app` | The SwiftUI app. `cd app && xcodegen generate`, then open `Stems.xcodeproj`. |
| `engine/stems_engine.py` | Does the separating. The app runs it as a helper and reads its progress. |
| `cleaner` | Does the cleaning up: [EasyAudio](https://github.com/lichess12345/EasyAudio) 1.0.4, unchanged, and the small program that runs it on a file. |
| `site` | The website, built with React and [Refract UI](https://refractui.com). `cd site && npm install && npm run build` writes it into `docs`, which GitHub Pages serves. `npm run dev` shows it while you work. |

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

## Cleaning up

The wand in the toolbar opens Clean Up, for the selected stems or all of them. **Clean up afterwards**, under Normalize, does it as
soon as a song is split. The cleaned copies go in a `cleaned` folder beside the originals, which are kept: Back to Original
undoes it. Playing, bouncing and exporting use the cleaned stems, which have sparkles by their names. Cleaned, Original and
Removed switch what you hear, and Removed is only what was taken out. If that sounds like music, it is too much.

All ten of EasyAudio's presets are there, and 177 of its controls: cleaning, de-clicking, restoring lows and highs, motion, the
three-band shaper and compressor, stereo and mid/side EQ. Left out are the ones that only matter live, or in its own window.
Auto Gain starts off, since it turns quiet leakage back up; it is under Level.

**Automatic** is gentle on every stem and stronger on vocals. It comes from a test on 30 seconds of one song whose true stems were
known, split into 4 at 10% overlap. The figure is how far a stem's sound is from the true one, in dB (log-spectral distance), so
lower is better:

| | Drums | Bass | Vocals | Everything else |
|---|---|---|---|---|
| As split | 2.21 | 1.81 | 2.65 | 2.38 |
| Full Mix Gentle | 2.20 | 1.81 | 2.54 | 2.39 |
| Stem Cleanup | 3.18 | 1.83 | 2.21 | 2.90 |
| Stem Cleanup, Mix 50% | 2.41 | 1.82 | 2.30 | 2.48 |

So it helps vocals most, and a strong preset on drums does harm. One song is little to go on: trust your ears over the table.

## MIDI

The keys button on a track writes the notes played in that stem as a `.mid` file, with
[MuScriptor](https://github.com/muscriptor/muscriptor) (its medium model). Drums, bass, vocals, piano and guitars come out as
that instrument alone, so leakage from the other stems doesn't turn into notes. Other stems keep whatever instruments
MuScriptor hears. The tempo and bar lines are taken from the whole song, so the MIDI of every stem lines up with the others and
with the audio. The notes are kept in the project's `midi` folder, and a second export of the same stem takes no time. A click
on the button while it works stops it.

MuScriptor's makers give its model only to a Hugging Face account that has accepted its license, so it can't be fetched for
you unasked. Once:

1. Accept the license at [huggingface.co/MuScriptor/muscriptor-medium](https://huggingface.co/MuScriptor/muscriptor-medium).
   It is free and granted at once. It is CC BY-NC 4.0, and adds that you must hold the rights to the music you transcribe.
2. `uvx hf auth login`
3. `stems download midi`, which fetches the model (1.2 GB) into Stems' folder in Application Support. When building by hand,
   `./prepare.sh` after step 2 puts it inside the app instead.

Until then everything else works, and the button says what is missing.

## Tempo and key

Each project shows its tempo and key under the song's name, measured once from the stems and kept in `project.json`. A beat
tracker hears the whole mix and finds the beat, then every onset in the drum stem sets the tempo to a hundredth of a beat per
minute. A song that drifts, as a live band does, shows its average as "about 65 BPM", and `stems measure` gives the range it
moves in. The key comes from the pitched stems, with the runner-up named when two keys fit nearly as well. MIDI files are
written at that tempo and carry the key signature.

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
stems clean "my song" --stems vocals --preset "Stem Cleanup" --set mix=0.5
stems play "my song"
stems bounce "my song" mix.mp3 --stems drums,bass
stems midi "my song" bass bassline.mid
stems measure "my song"
stems save "my song" ~/Desktop/song.stem
```

`stems help` lists the rest. A split is 6 stems at the option's own overlap unless told otherwise, whatever the app was last set
to. Results go to standard output and progress to standard error, `--json` gives JSON, and nothing is replaced without
`--force`. If the app has the project open, it shows the change at once.

## Putting it on another Mac

`./package.sh "Bobbi Humphrey - My Little Girl"` builds `dist/Stems <version>.zip`, with the projects you name inside: they
appear in the other Mac's library when Stems first opens there. That Mac needs Apple silicon and macOS 27. Everything is
inside, so the zip is about 1.1 GB and nothing has to be downloaded or installed.

The app is signed for development and not notarized, so macOS stops it the first time if it arrived by AirDrop or a download.
Open it once, then allow it in System Settings, Privacy & Security, Open Anyway. Copied over file sharing or from a disk, it
usually just opens.

## How it works

- **Engine.** A Python 3.12 with PyTorch, Demucs, DeFormer and MuScriptor, and the models, all in the app's `Resources/engine`. `prepare.sh`
  puts them together and checks the models against their published SHA-256.
- **DeFormer on a Mac.** The released forward pass holds all 12 stems in memory at once, about 17 GB in half precision. The
  engine runs the same weights one stem and a few frequency rows at a time, in half precision, in about 9 GB (20 GB on a Mac
  with 48 GB or more).
- **Using the whole Mac.** For 12 stems, a Metal kernel prepares the attention in one pass. With 48 GB of memory or more, the
  Neural Engine also takes part of the model's work while the GPU does the rest, and the CPU splits whole windows of its own.
  The Neural Engine's models are made on the first split and kept in `~/Library/Application Support/Stems/models/neural`.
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
- **Levels.** Each track shows its fader in decibels, to a tenth. Double-click the figure to type one. 0.0 is the stem as it was
  split, and the most a fader gives.
- **Track height.** ⌘↑ makes the tracks and their waveforms taller, ⌘↓ shorter. It is remembered.
- **Loop.** Drag along the strip above the times to set one. Drag its ends or its middle to change it, and click it to turn it
  on or off, or press C. Playback starts from the loop, goes round without a gap, and Return goes back to its start. The loop
  is saved with the project. An end dragged near the playhead snaps to it.
- **Zoom and scroll.** Pinch to zoom around the pointer and swipe sideways to scroll. With a mouse, hold Option and scroll to
  zoom, or Shift to go sideways. ⌘→ and ⌘← zoom, and Z goes between the loop and the whole song. The view follows the playhead
  until you scroll away from it.
- **Menus.** Everything on screen is also in the File, Split and Mix menus.
- **Keys.** As in Logic: Space plays and pauses, Return goes back to the beginning, C is the loop, comma and period go back and
  forward 10 seconds, Z and ⌘→ ⌘← zoom, ⌘↑ ⌘↓ change the tracks' height.
- **Bounce (⌘B).** Mixes the selected tracks at their fader levels into one 24-bit WAV or 320 kbps MP3. Click a track's
  name to select it, with ⌘ or ⇧ for more. Selected tracks are bounced even when muted; with none selected, the bounce is
  what you hear. A mix that would clip is turned down.
- **Export Stems (⇧⌘E).** Copies the selected stems, or all of them, into a new folder in the place you choose. These are
  the stems as split, without the faders.
- **Export to Logic.** Writes a `.fcpxml` where you choose (every stem on its own track from zero, at its fader level)
  and opens it in Logic Pro, which imports Final Cut Pro XML as a new project.
- **Export to Ableton Live.** Writes an `.als` set where you choose and opens it in Live: every stem on its own audio
  track from zero, at its fader level, muted if it is muted here, with the set at the song's tempo. The clips are
  unwarped, so they play exactly as split. Live has to be on the Mac, since the set is made from the empty one inside it.

## License

Stems is for non-commercial use, because two of its models are.

**Stems' own code** (the app, the engine, the program around the cleaner and the scripts) is copyright 2026-2027 Brandon Froehlich
and licensed under the GNU Affero General Public License, version 3 (`LICENSE`). Pass on a changed copy and you pass on its
source.

As an additional permission under section 7 of that license, you may run Stems' own code with, and distribute it alongside,
DeFormer, MuScriptor and their model weights, which have licenses of their own that the AGPL would otherwise not sit with.
This permission covers Stems' own code only. It can't add to what those licenses allow, and it doesn't extend to EasyAudio or
JUCE.

**What Stems is built on:**

| Part | From | License |
|---|---|---|
| DeFormer, code and weights | Meta | CC BY-NC 4.0 |
| MuScriptor, weights | Kyutai and Mirelo | CC BY-NC 4.0, and you must hold the rights to the music you transcribe |
| MuScriptor, code | Kyutai and Mirelo | MIT |
| Demucs, code and weights | Meta | MIT |
| beat_this, code and checkpoint | JKU Linz | MIT |
| EasyAudio (`cleaner/EasyAudio`, unchanged) and JUCE | lichess12345, Raw Material Software | AGPL-3.0 |

`lean_deformer` and `neural_layers` in `engine/stems_engine.py` run DeFormer's own forward pass in pieces. Treat them as adapted
from DeFormer, so CC BY-NC 4.0 applies to them as well.

None of the models are in this repository. `prepare.sh` fetches each from its maker, so each person gets them under the maker's
terms. There is no built app to download for the same reason: a copy of the app carries the models and the cleaner with it, and
whoever passes one on takes on all of the licenses above at once, including the source of the cleaner.
