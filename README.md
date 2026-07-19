# Splice

*splice — to join two lines into one, weaving the strands so the join holds.*

Splice is the quick audio + video chopper that macOS never shipped, in the
spirit of ChopShop: open a clip, cut out the parts you don't want, export.
There is no project file, no track stack, no render queue — the file you
opened is the session, and the timeline is just the list of pieces you kept.

## Features

- Opens video (`.mov` `.mp4` `.m4v`) and audio (`.m4a` `.mp3` `.wav` `.aiff`)
  via ⌘O, drag-drop onto the window, or drop on the Dock icon.
- Video preview player; audio-only files get a full-window waveform instead.
- Filmstrip + waveform strip along the bottom: thumbnails at even intervals,
  min/max PCM waveform, both stacked for video-with-audio. Click or drag to
  scrub; the playhead stays synced with playback.
- Transport: Space play/pause, ←/→ frame step (0.05 s for audio, ⇧ for 1 s),
  J/K/L shuttle up to 8×, including reverse.
- Chopping: I/O set in/out points, ⌘T trims to the selection, ⌫ cuts the
  selection out and closes the gap. S splits the segment at the playhead;
  click a segment to select it, ⌫ deletes it; drag segment edges for fine
  trims. Full undo/redo stack (⌘Z/⇧⌘Z).
- Preview plays the *edit* — cut ranges are skipped exactly, because playback
  runs off a rebuilt AVComposition, the same one the export uses.
- Export (⌘E): "Same as source" passthrough when the container allows it
  (falls back to a high-quality re-encode when it doesn't), H.264 1080p/720p,
  or audio-only `.m4a`. Progress bar, cancel, and Reveal in Finder when done.
- Mute-audio toggle for video exports, and a Save Audio Only… shortcut (⌥⌘E).
- DRM-protected and unreadable files are rejected with a clear error.
- Remembers your last export folder
  (`~/Library/Application Support/Splice/prefs.json`).

## Keyboard

| Key | Action |
| --- | --- |
| Space | Play / pause |
| ← / → | Step one frame (audio: 0.05 s) |
| ⇧← / ⇧→ | Step one second |
| J / K / L | Shuttle back / pause / forward |
| I / O | Set in / out point |
| ⌘T | Trim to selection |
| ⌫ | Cut selection out, or delete selected segment |
| S | Split at playhead |
| Esc | Clear marks and selection |
| ⌘Z / ⇧⌘Z | Undo / redo |
| ⌘E / ⌥⌘E | Export / save audio only |

## Build

```
./make-app.sh
```

Builds the release binary, generates the icon, assembles `Splice.app`, and
installs it to `/Applications`.

## Not yet

- Joining multiple source files into one timeline
- Transitions, titles, filters
- Recording
