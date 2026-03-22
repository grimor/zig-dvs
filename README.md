# zig-dvs

DVS (Digital Vinyl System) app written in Zig Strongly inspired by [xwax](https://github.com/xwax/xwax) project.

I've created this project to learn Zig and explore DSP and audio processing and to create a simple multi-platform DVS app for my scratching learning.

## Dependecies

[raylib](https://github.com/raylib-zig/raylib-zig) for UI
[miniaudio](https://github.com/mackron/miniaudio) for audio, and a small DVS core library.

## Requirements

- [Zig](https://ziglang.org/) 0.15.x

## Commands

```sh
zig build       # build
zig build run   # run
zig build test  # unit tests
```

Dependencies are declared in `build.zig.zon` (e.g. raylib-zig); Zig fetches them on first build.
