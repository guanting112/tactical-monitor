![Tactical Monitor: Evangelion-inspired system monitor screen saver for macOS](docs/cover.png)

# Tactical Monitor 統合戦術盤

[![CI](https://github.com/guanting112/tactical-monitor/actions/workflows/ci.yml/badge.svg)](https://github.com/guanting112/tactical-monitor/actions/workflows/ci.yml)
[![Release](https://img.shields.io/github/v/release/guanting112/tactical-monitor)](https://github.com/guanting112/tactical-monitor/releases/latest)
[![Downloads](https://img.shields.io/github/downloads/guanting112/tactical-monitor/total)](https://github.com/guanting112/tactical-monitor/releases)
[![License: MIT](https://img.shields.io/github/license/guanting112/tactical-monitor)](LICENSE)
![Platform: macOS 13+](https://img.shields.io/badge/platform-macOS%2013%2B-lightgrey?logo=apple)
![Swift 5.10+](https://img.shields.io/badge/Swift-5.10%2B-F05138?logo=swift&logoColor=white)
[![SwiftLint](https://img.shields.io/badge/lint-SwiftLint-4B32C3)](.swiftlint.yml)
[![ShellCheck](https://img.shields.io/badge/lint-ShellCheck-4EAA25?logo=gnubash&logoColor=white)](.github/workflows/ci.yml)

**An Evangelion-inspired system monitor screen saver for macOS.**

It turns an idle Mac into a retro anime control-room console: amber bordered panels, a
seven-segment clock that changes colour with the state, mint segmented bars, a hex field, phase harmonics and a three-way consensus
panel, all driven by live CPU, memory and network readings. Native Swift + Metal, no web view.

![Tactical Monitor going from idle to full load: the console turns from green to yellow to red](docs/demo.gif)

*From idle to full load: the clock, the cores and the consensus panel go from green through
yellow to red, and the alarm starts.* (Synthetic readings, drawn by the saver's own renderer.)

![Tactical Monitor in its nominal state](docs/screenshot.png)

When the system is overloaded the whole board goes into alarm:

![Tactical Monitor in its alarm state](docs/screenshot-alarm.png)

**UI reference:** the interface design is based on [EVA-UI](https://www.ff.bio/ui/evangelion)
(<https://www.ff.bio/ui/evangelion>), specifically its Original theme: the palette, typography and
component styling all follow it. Only the visual style is borrowed; nothing on screen uses
characters, logos or proper names from any existing work.

## Install

Requires macOS 13 or later. Either download a build or compile it yourself.

### Download

1. Get `TacticalMonitor-<version>.zip` from the
   [latest release](https://github.com/guanting112/tactical-monitor/releases/latest) and unzip it.
2. The build is ad-hoc signed and not notarized, and macOS quarantines anything downloaded, so
   clear the quarantine flag first:
   ```sh
   xattr -dr com.apple.quarantine ~/Downloads/TacticalMonitor.saver
   ```
3. Double-click `TacticalMonitor.saver` and let System Settings install it.

The download is a universal binary (Apple silicon and Intel). If you would rather not run a
binary that Apple has not checked, build from source instead.

### Build from source

- Xcode Command Line Tools (Swift 5.10 or later). The full Xcode is not needed:
  ```sh
  xcode-select --install
  ```
- Apple silicon or Intel. `build.sh` compiles for whatever this Mac is (Intel is untested).

```sh
git clone https://github.com/guanting112/tactical-monitor.git
cd tactical-monitor
./build.sh install
```

Either way, open System Settings → Screen Saver and pick **Tactical Monitor** under "Other".
How long the Mac waits before starting it is set in System Settings → Lock Screen.

Because the saver is compiled on your own Mac, there is no "unverified developer" warning.

## Themes

| Theme | |
|-------|---|
| **Original** | Amber, mint and red, as in the screenshots above. The default |
| **Mono** | The same console in black and white |

![Tactical Monitor in the Mono theme](docs/screenshot-mono.png)

To switch, open System Settings → Screen Saver, select **Tactical Monitor** and click
**Options…**. Pick a theme and click OK. A saver that is already running follows the change
within a second or two.

In Mono the states can no longer be told apart by colour, so read the words: the header shows
NOMINAL, CAUTION or CRITICAL, and the alarm still blinks.

## Update

With a downloaded build, install the new release over the old one. From source:

```sh
git pull
./build.sh install
killall legacyScreenSaver   # makes the system load the new build; "No matching processes" just means it was not running
```

## Uninstall

```sh
rm -rf ~/Library/Screen\ Savers/TacticalMonitor.saver
```

## What is on screen

| Panel | Content |
|-------|---------|
| Header 統合戦術盤 | Chip name, overall state (STANDBY / NOMINAL / CAUTION / CRITICAL) and a state plate (ALL GREEN / CAUTION / EMERGENCY) |
| 現在時刻 Local time | Seven-segment clock (large hours and minutes, smaller seconds) in the colour of the overall state: mint when nominal, yellow at CAUTION, red at CRITICAL. Also the date, CPU load band (IDLE / LOW / NORMAL / HIGH / DANGER) and the power source: 内部 INTERNAL when running on battery (with charge and time remaining), 外部 EXTERNAL on mains power or a desktop Mac |
| CPU LOAD 負荷率 | Utilisation across all cores, split into user / system / idle |
| MEMORY USED 使用率 | Memory in use, the same figure as "Memory Used" in Activity Monitor (app + wired + compressed) |
| LOAD AVERAGE 平均負荷 | 1, 5 and 15 minute load averages |
| UPTIME 稼働時間 | Time since boot, thermal state and swap in use |
| PROCESSOR CORES 演算核 | One 10-segment bar per logical core with a red line at 80 %. A core at 85 % or more turns red. Below: the last 120 seconds of CPU load (amber) and its system share (yellow), with a dotted red line at 85 % |
| MEMORY ALLOCATION 主記憶配分 | App, wired, compressed, cached files and free memory, memory pressure, swap, and the last 120 seconds of usage |
| NETWORK LINK 通信回線 | Download (blue) and upload (amber) rates over the Ethernet / Wi-Fi interfaces, the last 120 seconds as a mirrored chart (download above the centre line, upload below, scale adjusts to the peak), and the totals since the saver started |
| LOAD FIELD 六角場 | The number of lit hexagons follows CPU utilisation, growing outwards from the centre |
| PHASE HARMONICS 同調波形 | One wave per logical core. A wave's amplitude is that core's load, the bundle fans out in phase the more unevenly the cores are loaded (SYNC is 100 % when every core carries the same load), and it flows faster the busier the CPU is. A core at 85 % or more is drawn in red |
| TRIAD CONSENSUS 三層決議 | CPU, memory and thermal each cast a vote: a critical node votes 否決 (reject); the resolution passes with two or more 可決 (approve) |

State levels (`Telemetry` in `saver/Stats.swift`):

| Reading | CAUTION (yellow) | CRITICAL (red) |
|---------|------------------|----------------|
| CPU (mean of the last 3 seconds) | 60 % or more | 85 % or more |
| Memory | system memory pressure: warning | system memory pressure: critical |
| Thermal | `thermalState` serious | `thermalState` critical |

When any reading is critical the board goes into alarm: the EMERGENCY plate in the header blinks
every half second and the screen takes on a red wash. The hex field follows the CPU only: when the
CPU is critical its warning stripes turn red and start moving, and its label changes to 負荷限界.

- Readings are sampled once a second with `host_processor_info`, `host_statistics64`, `sysctl`,
  `getifaddrs` and `IOPowerSources`. None of them needs special permissions. A reading that cannot be obtained shows
  as 0 or `--`; it never stops the screen saver.
- There is no CPU figure during the first second (utilisation is the difference between two
  samples), so the state reads STANDBY.
- Panels switch on one after another each time the saver starts. After that the whole picture
  shifts by a few points every 90 seconds to avoid image retention.
- The layout is designed 1000 units tall and its width follows the screen: aspect ratios from 1.38
  to 1.9 (3:2, 16:10, 16:9) are filled; narrower (4:3, portrait) and wider (21:9) screens are
  centred with black bars.

## Development

```sh
./build.sh            # build only -> dist/TacticalMonitor.saver
./build.sh install    # build and install to ~/Library/Screen Savers
./build.sh preview    # build and play it in a window
./build.sh release    # universal build, zipped as dist/TacticalMonitor-<version>.zip (the version is in saver/Info.plist)
```

Environment variables for testing (only `./build.sh preview` reads them; System Settings does not):

| Variable             | Effect |
|----------------------|--------|
| `MONITOR_DEMO=0.3`   | Replaces the real readings with synthetic ones, from 0 (idle) to 1 (overloaded). `0.75` shows CAUTION, `1` shows the alarm |
| `MONITOR_THEME=mono` | Forces a theme (`original` or `mono`), whatever the Options sheet says |

In the preview window, press `O` to open the saver's Options sheet.

To see the installed saver react to real load, `tools/stress.sh` keeps every core busy for a
minute (`tools/stress.sh 60 30` waits 30 seconds first, time enough to start the saver).

Offscreen PNG renderer (the same Metal pipeline as the screen saver):

```sh
./build.sh render --stress 0.3 --out /tmp/nominal                 # -> /tmp/nominal.png (synthetic readings)
./build.sh render --stress 1 --scale 1 --out /tmp/alarm           # alarm state at 1x
./build.sh render --live 10 --out /tmp/live                       # this Mac's real readings, sampled for 10 seconds
./build.sh render --w 2560 --h 1440 --cores 8 --out /tmp/8core    # other screen sizes and core counts
./build.sh render --t 0.9 --frames 5 --step 0.3 --out /tmp/boot   # the power-on sequence
```

The cover, the screenshots above and the thumbnails shown in System Settings (`saver/thumbnail.png`,
`thumbnail@2x.png`) come from the renderer:

```sh
./build.sh cover                                                  # -> docs/cover.png
./build.sh gif                                                    # -> docs/demo.gif (needs ffmpeg)
./build.sh render --scale 1 --stress 0.3 --out docs/screenshot
./build.sh render --scale 1 --stress 1 --out docs/screenshot-alarm
./build.sh render --scale 1 --stress 0.3 --theme mono --out docs/screenshot-mono
./build.sh render --scale 1 --w 1440 --h 928 --stress 0.35 --out /tmp/thumb
sips -z 116 180 /tmp/thumb.png --out saver/thumbnail@2x.png
sips -z 58 90 /tmp/thumb.png --out saver/thumbnail.png
```

Tested on macOS 27.2 with Swift 6.4 on Apple silicon (M4 Max). The Intel slice of the release
build compiles but has not been run. The Metal shaders are compiled at
run time, so the full Xcode is not required. The saver is ad-hoc signed, which is fine for a Mac
that builds it itself.

### Static analysis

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
  `tools/cover.swift`: draws the repository cover; `tools/stress.sh`: loads every core for a while

## Credits

- Interface design reference: [EVA-UI](https://www.ff.bio/ui/evangelion) by Soham (ff.bio)
  (<https://www.ff.bio/ui/evangelion>). The panels, colours and type are modelled on its Original
  theme. No code from that project is used here; everything is redrawn natively in Swift and Metal.
- Fonts: [Barlow Condensed](https://github.com/jpt/barlow) and
  [Share Tech Mono](https://fonts.google.com/specimen/Share+Tech+Mono), both under the SIL Open
  Font License 1.1. The licence texts are in `assets/fonts/`.

## License

The source code is released under the [MIT License](LICENSE). The bundled fonts keep their own
licence (SIL Open Font License 1.1, see `assets/fonts/`).

This is an unofficial fan-made homage to a visual style. It is not affiliated with, authorised by
or endorsed by the rights holders of Neon Genesis Evangelion.
