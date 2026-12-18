# Development

How to build, preview, test and lint Tactical Monitor. Commands are run from the repository root.

## Building

```sh
./build.sh            # build only -> dist/TacticalMonitor.saver
./build.sh install    # build and install to ~/Library/Screen Savers
./build.sh preview    # build and play it in a window
./build.sh release    # universal build, zipped as dist/TacticalMonitor-<version>.zip (the version is in saver/Info.plist)
```

## Testing

Environment variables for testing (only `./build.sh preview` reads them; System Settings does not):

| Variable             | Effect |
|----------------------|--------|
| `MONITOR_DEMO=0.3`   | Replaces the real readings with synthetic ones, from 0 (idle) to 1 (overloaded). `0.75` shows CAUTION, `1` shows the alarm, and a value above 1 (`1.1`) makes all three triad nodes critical, which brings up the emergency card |
| `MONITOR_THEME=mono` | Forces a theme (`original` or `mono`), whatever the Options sheet says |

In the preview window, press `O` to open the saver's Options sheet.

To see the installed saver react to real load, `tools/stress.sh` keeps every core busy for a
minute (`tools/stress.sh 60 30` waits 30 seconds first, time enough to start the saver).
`tools/ramp.sh` raises the load gradually instead: a 30 second climb to 100 %, then one minute
held there (`tools/ramp.sh 60 120` for a 60 second climb and a two minute hold).

## Rendering images

Offscreen PNG renderer (the same Metal pipeline as the screen saver):

```sh
./build.sh render --stress 0.3 --out /tmp/nominal                 # -> /tmp/nominal.png (synthetic readings)
./build.sh render --stress 1 --scale 1 --out /tmp/alarm           # alarm state at 1x
./build.sh render --stress 1.1 --scale 1 --out /tmp/emergency     # all three nodes critical: the emergency card
./build.sh render --live 10 --out /tmp/live                       # this Mac's real readings, sampled for 10 seconds
./build.sh render --w 2560 --h 1440 --cores 8 --out /tmp/8core    # other screen sizes and core counts
./build.sh render --t 0.9 --frames 5 --step 0.3 --out /tmp/boot   # the power-on sequence
```

The cover, the screenshots in the README and the thumbnails shown in System Settings (`saver/thumbnail.png`,
`thumbnail@2x.png`) come from the renderer:

```sh
./build.sh cover                                                  # -> docs/cover.png
./build.sh gif                                                    # -> docs/demo.gif and docs/demo-emergency.gif (needs ffmpeg)
./build.sh render --scale 1 --stress 0.3 --out docs/screenshot
./build.sh render --scale 1 --stress 1 --out docs/screenshot-alarm
./build.sh render --scale 1 --stress 0.3 --theme mono --out docs/screenshot-mono
./build.sh render --scale 1 --w 1440 --h 928 --stress 0.35 --out /tmp/thumb
sips -z 116 180 /tmp/thumb.png --out saver/thumbnail@2x.png
sips -z 58 90 /tmp/thumb.png --out saver/thumbnail.png
```

## Tested on

macOS 27.2 with Swift 6.4 on Apple silicon (M4 Max). The Intel slice of the release
build compiles but has not been run. The Metal shaders are compiled at
run time, so the full Xcode is not required. The saver is ad-hoc signed, which is fine for a Mac
that builds it itself.

## Static analysis

Every push and pull request runs three checks in GitHub Actions (`.github/workflows/ci.yml`):
[SwiftLint](https://github.com/realm/SwiftLint) on the Swift sources,
[ShellCheck](https://www.shellcheck.net) on the shell scripts, and a universal build. To run the
linters locally:

```sh
brew install swiftlint shellcheck
swiftlint lint --strict            # rules are in .swiftlint.yml
shellcheck build.sh tools/*.sh
```

With only the Command Line Tools installed (no Xcode), SwiftLint cannot find SourceKit by itself;
point it there:

```sh
DYLD_FRAMEWORK_PATH="$(xcode-select -p)/usr/lib" swiftlint lint --strict
```

## Source layout

- `saver/TacticalMonitorView.swift`: the `ScreenSaverView`, with the CAMetalLayer, a 30 Hz timer,
  the once-a-second sampling and the Options sheet
- `saver/Stats.swift`: system sampling (`Sampler`), readings and state levels (`Telemetry`),
  synthetic data
- `saver/Dashboard.swift`: the layout and every panel (`P` is the palette, `Theme` the themes)
- `saver/Canvas.swift`: the drawing layer. Each frame is drawn as a list of rectangles, lines and
  sprites; text and polygons are rasterised with Core Graphics into an atlas the first time they
  are used
- `saver/Renderer.swift`, `saver/Shaders.swift`: Metal drawing, halation and compositing
- `assets/fonts/`: Barlow Condensed and Share Tech Mono. Kanji use Hiragino Mincho ProN W6, which
  ships with macOS
- `tools/render.swift`: the offscreen renderer; `tools/PreviewHost.swift`: the preview window;
  `tools/cover.swift`: draws the repository cover; `tools/stress.sh`: loads every core for a while; `tools/ramp.sh`: the same, climbing gradually
