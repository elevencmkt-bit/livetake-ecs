# LiveTake ECS

Mac app by Eleven Creative Studio: short 9:16 videos (up to 30 s) from a few 4K clips, cut on the beat of a music track, with an editable timeline. Runs next to LiveFrame ECS on the same Mac.

## What it does (stage 1a)

1. Drop 3–8 short clips and a music track (or use the generated test beat to try it).
2. The AI reads the track (beats, the "1" of each bar, energy: calm, build-up, drop) and each clip (movement, camera shake, focus, exposure, faces, where the interest is, and the macOS image quality score on macOS 15+). Everything runs on the Mac, no paid API, no internet.
3. It builds the first edit on the beat: calm parts get longer shots (2–4 beats), the drop gets quick cuts (1–2 beats), shots with action get more time, never three shots in a row with the same length, the best shot opens, the rest follow the recording time. Up to 30 s.
4. Editable timeline: drag to reorder, drag the edges to trim (cuts snap to the beat), "Swap this shot" asks the AI for another moment of the same length without touching the rest, framing left/center/right or any position, duplicate, remove, undo/redo. "New edit" gives a new variation.
5. The preview plays the original files with the cuts and framing applied live (nothing is rendered), so every change shows immediately.
6. Export 9:16, 1080×1920, H.264 + AAC, to Movies › LiveTake.

![LiveTake editor](docs/editor.png)

## Measured times (CI, GitHub's virtual Mac, 5 generated 4K clips, 33 s of footage)

| Step | Time |
|---|---|
| Music: beats and energy | 0.1 s |
| Reading the 5 clips (two at a time, low priority) | 22 s |
| AI edit | < 10 ms |
| Preview after any edit | instant (nothing is rendered) |
| Export 1080×1920, 28 s video | 4.4 s |

A real Apple Silicon Mac should be faster than the virtual one. The app shows the times measured on Levi's Mac under "Times on this Mac".

## Build

- On the Mac: double-click `Montar LiveTake.command` (needs Apple's Command Line Tools, free). The DMG lands on the Desktop.
- CI (GitHub Actions, macOS): tests, the DMG, a sample export from generated 4K clips with the timings, and a screenshot of the editor, as the "LiveTake" artifact of each run.

## Layout

- `Sources/LiveTakeCore`: music analysis, shot picking, the AI edit, timeline edits, undo (pure Swift, unit tested).
- `Sources/LiveTakeMedia`: reading clips and music, live composition, export (AVFoundation, Vision).
- `Sources/LiveTakeUI`: the editor (SwiftUI).
- `Sources/livetake-cli`: headless tool for CI (auto-edit with timings, screenshot, test beat, generated clips).

The test beat is generated in code and is only for trying the app. Client videos always use a licensed track that Levi chooses.
