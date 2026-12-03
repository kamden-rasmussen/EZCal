#!/usr/bin/env bash
# Records the website's screenshots and clips from demo data, without screen-recording permission
# or taking over keyboard/mouse.   scripts/site-demo/record.sh [stills,views,create,move,palette,findtime,tasks,coworkers,details]
set -euo pipefail
cd "$(dirname "$0")/../.."
T=$PWD/scripts/site-demo; W=$PWD/build/site-demo
command -v ffmpeg >/dev/null || { echo "ffmpeg missing: brew install ffmpeg"; exit 1; }
mkdir -p "$W/src" "$W/frames"
rm -rf "$W/src/Sources" "$W/src/Resources"; cp -R Sources Resources "$W/src/"
cp Sources/EZCal/Core/Secrets.swift.example "$W/src/Sources/EZCal/Core/Secrets.swift"   # no real secrets
cp "$T/DemoDirector.swift" "$W/src/Sources/EZCal/"
python3 -I "$T/patch.py" "$W/src"
cat > "$W/src/Package.swift" <<'P'
// swift-tools-version:5.9
import PackageDescription
let package = Package(name: "EZCal", platforms: [.macOS(.v14)],
    targets: [.executableTarget(name: "EZCal", path: "Sources/EZCal", exclude: ["Core/Secrets.swift.example"])])
P
(cd "$W/src" && swift build -c release > ../swift.log 2>&1) || { grep -E "error:" "$W/swift.log" | head; exit 1; }
A=$W/EZCalDemo.app; rm -rf "$A"; mkdir -p "$A/Contents/MacOS" "$A/Contents/Resources"
cp "$(cd "$W/src" && swift build -c release --show-bin-path)/EZCal" "$A/Contents/MacOS/EZCal"
cp Resources/Info.plist "$A/Contents/Info.plist"; cp Resources/AppIcon.icns "$A/Contents/Resources/" 2>/dev/null || true
# separate bundle ID (own preferences/Keychain); high version hides the "Update available" pill
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier com.ezcal.app.demo" -c "Add :LSUIElement bool true" -c "Set :CFBundleShortVersionString 99.0.0" "$A/Contents/Info.plist"
codesign --force --sign - "$A" 2>/dev/null
SCENES=${1:-}
if [ -z "$SCENES" ]; then rm -rf "$W/frames"; mkdir -p "$W/frames"; else for s in ${SCENES//,/ }; do rm -rf "$W/frames/$s"; done; fi
env EZCAL_DEMO=1 EZCAL_DIRECTOR="$W/frames" ${SCENES:+EZCAL_SCENES="$SCENES"} perl -e 'alarm 900; exec @ARGV' "$A/Contents/MacOS/EZCal"
"$T/encode.sh"
