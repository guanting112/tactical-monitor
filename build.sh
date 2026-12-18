#!/bin/bash
# Build dist/TacticalMonitor.saver (native Swift + Metal macOS screen saver).
#   ./build.sh                 build
#   ./build.sh install         build and copy the saver to ~/Library/Screen Savers
#   ./build.sh preview         build and open it in a window (MONITOR_DEMO=0..1 shows synthetic readings)
#   ./build.sh render [args]   build the offscreen PNG renderer and run it (see tools/render.swift)
#   ./build.sh cover           redraw docs/cover.png, the repository cover (see tools/cover.swift)
#   ./build.sh gif             redraw docs/demo.gif, the idle-to-emergency animation, and docs/demo-emergency.gif,
#                              the emergency card on its own (needs ffmpeg)
#   ./build.sh release         build a universal (arm64 + x86_64) saver and zip it as dist/TacticalMonitor-<version>.zip
set -euo pipefail
cd "$(dirname "$0")"

DIST=dist
SAVER="$DIST/TacticalMonitor.saver"
ENGINE=(saver/Stats.swift saver/Canvas.swift saver/Dashboard.swift saver/Renderer.swift saver/Shaders.swift)
ARCH="$(uname -m)"   # arm64 (Apple silicon) or x86_64 (Intel), whatever this Mac is
FLAGS=(-O -enforce-exclusivity=unchecked -parse-as-library -target "$ARCH-apple-macos13.0")

rm -rf "$SAVER"
mkdir -p "$SAVER/Contents/MacOS" "$SAVER/Contents/Resources"
cp saver/Info.plist "$SAVER/Contents/Info.plist"
cp assets/fonts/*.ttf "$SAVER/Contents/Resources/"
[ -f saver/thumbnail.png ] && cp saver/thumbnail.png saver/thumbnail@2x.png "$SAVER/Contents/Resources/" 2>/dev/null || true

# this Mac's architecture by default; a release carries both
ARCHS=("$ARCH")
[ "${1:-}" = release ] && ARCHS=(arm64 x86_64)
SLICES=()
for A in "${ARCHS[@]}"; do
  swiftc -O -enforce-exclusivity=unchecked -parse-as-library -target "$A-apple-macos13.0" \
    -module-name TacticalMonitor -emit-executable -Xlinker -bundle \
    -framework ScreenSaver -framework Metal -framework MetalPerformanceShaders -framework QuartzCore -framework IOKit \
    -o "$DIST/TacticalMonitor-$A" "${ENGINE[@]}" saver/TacticalMonitorView.swift
  SLICES+=("$DIST/TacticalMonitor-$A")
done
lipo -create "${SLICES[@]}" -output "$SAVER/Contents/MacOS/TacticalMonitor"
rm -f "${SLICES[@]}"
codesign --force --sign - "$SAVER"
echo "built $SAVER"

case "${1:-}" in
  install)
    DEST="$HOME/Library/Screen Savers"
    mkdir -p "$DEST"
    rm -rf "$DEST/TacticalMonitor.saver"
    cp -R "$SAVER" "$DEST/"
    echo "installed to $DEST/TacticalMonitor.saver"
    ;;
  preview)
    swiftc "${FLAGS[@]}" -module-name PreviewHost -framework ScreenSaver -o "$DIST/preview-host" tools/PreviewHost.swift
    "$DIST/preview-host" "$SAVER"
    ;;
  render)
    shift
    swiftc "${FLAGS[@]}" -module-name MonitorRender -framework IOKit -o "$DIST/monitor-render" "${ENGINE[@]}" tools/render.swift
    "$DIST/monitor-render" "$@"
    ;;
  release)
    VERSION="$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" saver/Info.plist)"
    ZIP="$DIST/TacticalMonitor-$VERSION.zip"
    rm -f "$ZIP"
    ditto -c -k --keepParent "$SAVER" "$ZIP"
    echo "packed $ZIP"
    shasum -a 256 "$ZIP"
    ;;
  gif)
    command -v ffmpeg >/dev/null || { echo "ffmpeg is needed for the GIF (brew install ffmpeg)" >&2; exit 1; }
    swiftc "${FLAGS[@]}" -module-name MonitorRender -framework IOKit -o "$DIST/monitor-render" "${ENGINE[@]}" tools/render.swift
    # gif <file> <dither> <renderer arguments>: frames at 10 a second, starting at t = 40, as a GIF with its own palette
    gif() {
      local out="$1" dither="$2"
      shift 2
      rm -rf "$DIST/gif"
      mkdir -p "$DIST/gif"
      "$DIST/monitor-render" --w 960 --h 624 --scale 1 --t 40 --step 0.1 "$@" --out "$DIST/gif/f" >/dev/null
      ffmpeg -v error -y -framerate 10 -i "$DIST/gif/f-%03d.png" -filter_complex \
        "[0:v]split[a][b];[a]palettegen=max_colors=128:stats_mode=diff[p];[b][p]paletteuse=dither=$dither:diff_mode=rectangle" \
        "$out"
      rm -rf "$DIST/gif"
      echo "wrote $out"
    }
    # 16 s: 3 s idle, 5 s of rising load, the alarm, then from 11 s the emergency card
    gif docs/demo.gif bayer:bayer_scale=4 --stress 0.06 --stress-to 1 --ramp-at 3 --ramp-over 5 --then-to 1.1 --then-at 10.9 --frames 160
    # 5 s of the emergency card: the word passes twice and the plates come round once, so the card loops.
    # Nearly every pixel changes in every frame, so it is drawn smaller and without dithering to keep the file small
    gif docs/demo-emergency.gif none --w 720 --h 468 --stress 1.1 --frames 50
    ;;
  cover)
    swiftc "${FLAGS[@]}" -module-name MonitorCover -framework IOKit -o "$DIST/monitor-cover" "${ENGINE[@]}" tools/cover.swift
    "$DIST/monitor-cover" "$DIST/cover@2x.png"
    sips -z 640 1280 "$DIST/cover@2x.png" --out docs/cover.png >/dev/null
    echo "wrote docs/cover.png"
    ;;
esac
