# LiveTake ECS

Mac app by Eleven Creative Studio: short 9:16 videos (up to 30 s) from a few 4K clips, cut on the beat of a music track, with an editable timeline. Runs next to LiveFrame ECS on the same Mac.

## What it does

**Projects (home screen).** Every project is listed with its cover, like LiveFrame's events: New project, Open, Rename, Delete (with confirmation; the project goes to the Trash, the clips are never touched). A project keeps the clips (where they are on the Mac, plus what the AI read from them), the track, the edit and the look, and reopens where it was left. Saved automatically in `~/Library/Application Support/LiveTake/Projects`.

**Stage 1 · the AI edit (approved, unchanged).**
1. Drop 3–8 short clips and a music track (or use the generated test beat to try it).
2. The AI reads the track (beats, the "1" of each bar, energy: calm, build-up, drop) and each clip (movement, camera shake, focus, exposure, faces, where the interest is, and the macOS image quality score on macOS 15+). Everything runs on the Mac, no paid API, no internet.
3. It builds the first edit on the beat: calm parts get longer shots (2–4 beats), the drop gets quick cuts (1–2 beats), shots with action get more time, never three shots in a row with the same length, the best shot opens, the rest follow the recording time. Up to 30 s.
4. Editable timeline (a click selects exactly the shot under the cursor, at any zoom or scroll; the trim handles stay inside the selected shot): drag to reorder, drag the edges to trim (cuts snap to the beat), "Swap this shot", framing left/center/right or any position, duplicate, remove, undo/redo, "New edit".
5. **Mark IN / OUT and drop it on the timeline** (micro edit over the AI edit): click a clip in the gallery and it opens in the preview area (source viewer). Play it, scrub the strip, mark IN and OUT (buttons, the **I** and **O** keys, or drag the yellow edges). Drag the piece (the picture, the "Drag to the timeline" card, or the gallery tile itself) between two shots: it becomes a new shot there, the shots after it move later, and its cut snaps to the nearest beat (the in-point stays where it was marked). "Add at playhead" does the same without dragging. If the video would pass 30 s, the end is shortened on a beat. The new shot takes the project's conversion, colour, LUT, sharpness and fades (flash and zoom are per shot, off until turned on), and can be trimmed, moved, swapped and undone like any other. Clicking a shot on the timeline (or Esc) brings the edit back to the preview.

**Stage 2 · treatment, effects, text, output.** The inspector has three tabs:
- **Edit** (the selected shot): as before, plus *Flash on this cut* and *Dynamic zoom* per shot.
- **Color** (the clip of the selected shot, all its shots): S-Log conversion on/off for this clip, LUT filters (import `.cube`, chosen by name, intensity), what the camera file says (S-Log2, S-Log3 or none), exposure, contrast, highlights, shadows, saturation, temperature, tint; Reset, Copy to all clips, Before/after.
- **Video** (the whole project): colour conversion *None / S-Log2 → Rec.709 / S-Log3 → Rec.709*, fade in, fade out, flash on all cuts, Dynamic zoom on all shots and its strength, title and end card (both off by default), output sharpness (25% by default, 0 = off) and the export size.

Order of the treatment, every frame: framing 9:16 + zoom → S-Log conversion → light and colour → creative LUT → sharpness → fades / flash → text.

- **S-Log conversion** is computed in code from Sony's published curves and gamuts (S-Log2 + S-Gamut, S-Log3 + S-Gamut3.Cine), with a soft highlight roll-off; no third-party LUT file is shipped. If the camera's metadata says S-Log (the `M01.XML` next to the clip, or the same XML inside the file), the app suggests turning it on. Only the clip's own `CaptureGammaEquation` value decides S-Log3; when the file mentions S-Log without it, the suggestion is S-Log2 (what Levi records on the A7 III). The Color tab shows what each clip's file says and offers to switch when the project is on the other curve.
- **Flash** peaks exactly on the cut (cuts sit on the beat); **fades** go to/from black with the music; **Dynamic zoom** starts 8% closer (adjustable 3–15%) and opens to the whole frame by the end of the shot.
- **Before / after, side by side** (⌘B, or the button under the preview / in the Color tab): two full 9:16 frames, BEFORE (the original, framed only) on the left and AFTER (conversion, light and colour, LUT, sharpness) on the right, same frame and same moment, following the playhead. The clips panel steps aside so both are large, the Color tab opens with the shot under the playhead, and every change shows on AFTER right away. **Larger** (⇧⌘F) also hides the timeline and shows a scrub bar; scrubbing selects the shot on screen. Fades, flash and text are not drawn while comparing, so both sides show the picture itself. Turn it off to go back to the normal layout.
- The preview plays the original files; colour, effects and text are drawn on the GPU per frame, so every change shows immediately (nothing is rendered ahead). With the video paused, every slider, LUT, Reset and Copy to all clips repaints the large preview (single, or AFTER in the comparison) while dragging, up to 30 times a second. The colour is judged there: the Color tab has no small thumbnails.

**Export 9:16** to Movies › LiveTake, with the estimated size shown before exporting:
- 1080×1920, H.264, 16 Mb/s (default, for social media): about 61 MB for 30 s.
- 2160×3840, HEVC, 28 Mb/s: about 107 MB for 30 s. From a horizontal 4K clip the 9:16 window has about 1215×2160 real pixels, so the 4K file keeps all the detail there is, scaled up.

![LiveTake editor](docs/editor.png)

![LiveTake projects](docs/projects.png)

## Measured times (CI, GitHub's virtual Mac, 5 generated 4K clips, 33 s of footage, 28 s video)

| Step | 0.1.0 run | 0.2.0 run |
|---|---|---|
| Music: beats and energy | 0.1 s | 0.1–0.3 s |
| Reading the 5 clips (two at a time, low priority) | 22 s | 67–71 s (slower runner: the plain export also took 2.6× longer) |
| AI edit | < 10 ms | < 10 ms |
| Preview after any edit or look change | instant | instant (colour, effects and text are drawn per frame, nothing is rendered ahead) |
| Export 1080×1920, no treatment | 4.4 s | 11.6 s |
| Export 1080×1920, S-Log2 + colour + flash + zoom + fades + text | — | 16.9 s |
| Export 2160×3840 HEVC, same look | — | 36.3 s |

The virtual Mac has no real GPU, so a real Apple Silicon Mac should be much faster. The app shows the times measured on Levi's Mac under "Times on this Mac".

## Build

- On the Mac: double-click `Montar LiveTake.command` (needs Apple's Command Line Tools, free). The DMG lands on the Desktop.
- CI (GitHub Actions, macOS): tests, the DMG, sample exports from generated 4K clips with the timings (plain, with the full look, and 4K HEVC), and screenshots (editor, color, video, export, projects), as the "LiveTake" artifact of each run.

## Layout

- `Sources/LiveTakeCore`: music analysis, shot picking, the AI edit, timeline edits, undo, colour science (S-Log), .cube reader, effect timing, the project file (pure Swift, unit tested).
- `Sources/LiveTakeMedia`: reading clips and music, live composition, the frame renderer (Core Image), text, LUT library, S-Log detection, export (AVFoundation, Vision).
- `Sources/LiveTakeUI`: projects and the editor (SwiftUI).
- `Sources/livetake-cli`: headless tool for CI (auto-edit with timings, screenshot, test beat, generated clips).

The test beat is generated in code and is only for trying the app. Client videos always use a licensed track that Levi chooses.
