# Stems design

It should look like an app Apple ships with macOS 27. Notes is the reference for the window (chosen by the user, 2026-12-28).

- **Window:** a split view. The sidebar runs to the top of the window and holds the window buttons, New Split and the sidebar button. The song's name and length are the window's title and subtitle. Actions on the open song sit in the toolbar.
- **Controls:** the system's own, in the system font and accent color. Glass only on what floats: toolbar buttons, main buttons, the playback capsule.
- **Color belongs to the stems.** Each has its own system color, for its waveform and, at 20%, its lane.
- **What can be heard is in color, what can't is gray**, name and waveform alike. Mute on is solid blue with a white M, solo on is solid yellow with a black S, in front or not (`TrackSwitch`).
- **Selected tracks** have the accent color at 22% behind their name and controls.
- **Waveforms:** rounded bars, 2 pt wide and 1 pt apart (`Bars`), for tracks and for recording.
- **Icon:** a source file across the full width, centered, with three narrower stems coming out from behind its top and bottom, overlapping (asked for by the user, 2026-12-28). Drawn like the tracks in the app: pale lanes with thin rounded bars in the track color. No heavy blocks of color, and no bar is cut by an overlap.
- **Menus:** everything on screen is also in the menu bar.
