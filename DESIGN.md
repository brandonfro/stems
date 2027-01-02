# Stems design

It should look like an app Apple ships with macOS 27. Notes is the reference for the window (chosen by the user, 2026-12-28).

- **Window:** a split view. The sidebar runs to the top of the window and holds the window buttons, New Split and the sidebar button. The song's name and length are the window's title and subtitle. Actions on the open song sit in the toolbar.
- **Controls:** the system's own, in the system font and accent color. Glass only on what floats: toolbar buttons, main buttons, the playback capsule.
- **Color belongs to the stems.** Each has its own system color, for its waveform and, at 20%, its lane.
- **What can be heard is in color, what can't is gray**, name and waveform alike. Mute on is solid blue with a white M, solo on is solid yellow with a black S, in front or not (`TrackSwitch`).
- **Selected tracks** have the accent color at 22% behind their name and controls.
- **Waveforms:** rounded bars, 2 pt wide and 1 pt apart (`Bars`), for tracks and for recording.
- **Loop:** as Logic's cycle area. A strip above the times holds it, solid yellow when on and gray when off, with a 1 pt yellow line down the tracks at each end.
- **Zoom:** the bars keep their size at any zoom; only the song under them stretches. The scroll bar above the playback capsule is there only while zoomed in.
- **Icon:** three stems of the same length stacked down the tile with a gap between them, not overlapping (asked for by the user, 2026-12-28). Drawn like the tracks in the app: pale lanes with rounded bars, in the first three track colors. No heavy blocks of color and no source file.
- **Before a split:** one card with a thick slider, a dot for each stop, and an ∞ button past its end (after a picture from the user, 2026-12-28). The setting's name is in the accent color with the model under it, the quickest setting and reset are in the corners. The time it takes is under the card. While splitting, the same card shows the progress.
- **Levels:** decibels to one decimal, small and gray at the end of each fader (asked for by the user, 2026-12-30).
- **Clean Up:** an inspector on the right, as in Pages. Preset, what to listen to, then EasyAudio's sections, all closed. Sparkles by a track's name mean it was cleaned.
- **Welcome screen** (only in a build without the engine inside): the icon, one list of downloads, one button. A bar appears only on the row that is downloading, with one bar for everything below. The icon also stands on the empty start screen.
- **Sidebar:** one plain list until a project is saved, then two headings: Saved for .stem files, Splits for the library.
- **MIDI:** a keys button on every track, after mute and solo and drawn like them (asked for by the user, 2027-01-01). While it works it shows a small round progress, and a click stops it.
- **Menus:** everything on screen is also in the menu bar.
- **Tempo and key:** at the end of the line under the song's name, as in "75.26 BPM, F major" (asked for by the user, 2027-01-01). A tempo that drifts reads "about 65 BPM". Measured once and kept in the project.
