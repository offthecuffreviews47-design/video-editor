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
- Detach a video clip’s audio without moving the video: choose Edit → Detach/Reattach Audio for Selected Video Clip. The detached audio appears on a separate lane with a waveform.
- Build and play a sequential AVFoundation composition from timeline media using the selected sequence frame duration; video and audio tracks are assembled asynchronously after media metadata loads. The timeline playhead follows sequence playback and matching media preview playback, and auto-scrolls to remain visible.
- Include a standalone C++20 frame-based timeline core with rational frame rates, clip source ranges, split, trim, move, ripple-delete, duration calculation, and undo/redo history.
- Choose a project frame-rate setting: 23.976, 24, 25, 29.97, 30, 50, 59.94, or 60 fps.
- Source files remain at their original media frame rates; project frame rate is a separate sequence setting.
- Persist detached audio links and track positions in project files; mix detached audio into sequence playback and movie export.
- Relink missing project media by selecting the missing library item and choosing File → Relink Selected Media; all timeline clips using that source update together.
- Add up to eight video lanes and eight audio lanes; route clips between lanes, save lane counts and positions in projects, and drop media directly onto a lane.
- Mixer strips are generated from the project’s audio lanes. Each lane has a saved fader and pan setting; faders are applied to sequence playback and movie export.

## Important implementation status
The timeline UI is connected to a frame-based editing core. Primary-storyline clips support selection, split, edge trimming, moving/reordering, ripple delete, roll, slip, and slide edits, undo/redo, and snapping to neighboring clip edges or the playhead. Shift-drag a clip body to slip it; Option-drag between adjacent clips to slide. Sequence playback builds an AVFoundation composition from each clip’s source range and timeline position. The timeline can contain clips on secondary video and audio lanes. Sequence playback and export build independent video tracks and composite active clips by video lane, with higher lanes layered above lower lanes. Audio from any audio lane is mixed with its saved fader level. Pan, mute, solo, live meters, buses, and inserts are not connected yet.

## Product roadmap
1. Project document model: save/open projects, media relinking, sequence settings and exact rational frame rates. (Initial implementation complete.)
2. Timeline engine: real clip instances, source in/out points, track routing, snapping, blade, ripple/roll/slip/slide edits, undo/redo. (Primary-storyline editing, linked audio detachment, waveform display, configurable video/audio lanes, and clip routing are implemented; multi-lane compositing polish remains.)
3. Playback engine: AVMutableComposition-based sequence playback with selected sequence frame duration and mixed source frame rates. (Initial sequence playback, playback-following auto-scroll, and per-audio-lane faders are implemented; pan/mute/solo routing and further compositing polish remain.)
4. Export: AVFoundation export assembles independent video tracks, composites overlapping clips by lane, preserves source transforms, applies the selected sequence frame duration, and mixes audio with per-lane faders. Export now offers QuickTime MOV or MPEG-4 containers and source/best-available, 1080p, 720p, 480p, or 360p export options. Explicit codec selection, custom dimensions, export frame-rate override, progress/cancel controls, and broader export validation remain.
5. Audio engine: lane faders now affect playback/export; pan, mute/solo, buses, sends, inserts, automation and live meters remain. Planned next: complete pan/mute/solo routing and live meters before buses, sends, inserts and automation.
6. Editorial finishing: color grading, scopes, effects, transitions, titles, generators, proxies and background rendering. Suggested order: titles and transitions, basic color controls/scopes, then effects, generators, proxies and background rendering.
7. Extensibility: document a third-party plugin SDK and bundle format after the core editing, playback, export and audio workflows are stable.

## Build
```bash
cmake -S . -B build -DCMAKE_BUILD_TYPE=Release -DCMAKE_OSX_ARCHITECTURES=x86_64
cmake --build build --config Release
```
