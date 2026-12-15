# NOCTURNE Video

A native, Intel-first macOS nonlinear video editor designed around a magnetic timeline, professional color tools, and a dedicated multichannel audio mixer.

## Initial platform target

- macOS 13.0+
- Intel x86_64
- C++ and Objective-C++
- CMake build system
- AppKit for the native desktop shell
- AVFoundation, Core Media, VideoToolbox, and Metal for media workflows

The CI runner may use Apple Silicon hardware, but release binaries are explicitly compiled for **x86_64**.

## Product priorities

1. Native editor shell and project foundation.
2. Magnetic timeline model and editing operations.
3. Media import, playback, thumbnails, and proxy workflows.
4. Dedicated audio mixer with track strips, buses, sends, inserts, metering, and automation.
5. Color grading, effects, transitions, titles, and export.
6. Public plugin SDK and the `.nfxplugin` bundle format.

## Audio mixer design

The mixer is a first-class workspace, not a decorative panel. Its eventual signal path is:

`Timeline clips → track processing → track faders/pan → buses and sends → master output → monitoring/export`

The same routing and automation model must drive playback and final export. The first UI milestone establishes the mixer workspace; actual audio graph processing, metering, automation, and plugin hosting will be implemented in subsequent milestones.

## Build

```bash
cmake -S . -B build -DCMAKE_BUILD_TYPE=Release -DCMAKE_OSX_ARCHITECTURES=x86_64
cmake --build build --config Release
```

The app is intentionally being built incrementally. A visible control is not considered implemented until it is connected to the underlying editing or media engine.
