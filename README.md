# NOCTURNE Video

A native macOS nonlinear video editor, built in working, testable milestones.

## Platform target
- macOS 13.0+
- Intel x86_64 release builds
- Objective-C++ / C++20
- AppKit, AVKit, AVFoundation, Core Media, VideoToolbox, and Metal
- CI builds and packages the Intel app; no local Xcode installation is required.

## Current functional milestone
- Import multiple video, audio, and still-image files into the media library.
- Select an imported video to open it in the native AVKit viewer and play it.
- Add imported items to a multi-lane timeline layout.
- Choose a project frame-rate setting: 23.976, 24, 25, 29.97, 30, 50, 59.94, or 60 fps.
- Source files remain at their original media frame rates; project frame rate is a separate sequence setting.
- Expanded mixer workspace with twelve horizontally scrollable channel strips.

## Important implementation status
The current timeline is an early editing interface, not yet a complete NLE engine. Timeline clip blocks are currently a visual representation; trimming, splitting, magnetic clip movement, transitions, and sequence rendering are not implemented yet. The frame-rate selector currently sets the sequence UI setting; frame-accurate composition playback and export at that timebase are still to be implemented. Mixer strips are currently a layout and do not yet process the audio signal. These are explicit next engineering milestones.

## Product roadmap
1. Project document model: save/open projects, media relinking, sequence settings and exact rational frame rates.
2. Timeline engine: real clip instances, source in/out points, track routing, snapping, blade, ripple/roll/slip/slide edits, undo/redo.
3. Playback engine: AVMutableComposition-based sequence playback with selected sequence frame duration and mixed source frame rates.
4. Export: frame-accurate video/audio render pipeline, codecs, resolution and frame-rate controls.
5. Audio engine: functional multichannel mixer, track faders/pan, buses, sends, inserts, automation and meters shared by playback/export.
6. Color grading, scopes, effects, transitions, titles, generators, proxies and background rendering.
7. Documented third-party plugin SDK and bundle format.

## Build
```bash
cmake -S . -B build -DCMAKE_BUILD_TYPE=Release -DCMAKE_OSX_ARCHITECTURES=x86_64
cmake --build build --config Release
```
