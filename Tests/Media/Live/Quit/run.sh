#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../../../.."
source ./sparkle.config
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
contents="$work/Test.app/Contents"
mkdir -p "$work/recordings" "$contents/MacOS"
cat > "$contents/Info.plist" <<XML
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleName</key><string>ScreenshotkaQuitCheck</string>
<key>CFBundleIdentifier</key><string>com.local.screenshotka.quit-check</string>
<key>CFBundleVersion</key><string>$APP_BUILD</string>
<key>CFBundleExecutable</key><string>ScreenshotkaQuitCheck</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>LSUIElement</key><true/>
<key>SUEnableAutomaticChecks</key><false/>
<key>SUFeedURL</key><string>$SPARKLE_FEED_URL</string>
<key>SUPublicEDKey</key><string>$SPARKLE_PUBLIC_KEY</string>
</dict></plist>
XML
src=()
for f in Sources/Screenshotka/*.swift; do
    if [ "$f" != Sources/Screenshotka/main.swift ]; then src+=("$f"); fi
done
program="$contents/MacOS/ScreenshotkaQuitCheck"
swiftc -F "$PWD/Vendor/Sparkle" -framework Sparkle -Xlinker -rpath -Xlinker "$PWD/Vendor/Sparkle" \
    "${src[@]}" Tests/Media/Live/Quit/main.swift -o "$program"
python3 - "$program" "$work/recordings" <<'PY'
from pathlib import Path
import json
import subprocess
import sys
process = subprocess.run(sys.argv[1:], timeout=30)
if process.returncode == 4:
    sys.exit(0)
process.check_returncode()
files = list(Path(sys.argv[2]).glob("*.mp4"))
assert len(files) == 1 and not files[0].name.startswith(".")
data = subprocess.check_output(["ffprobe", "-v", "error", "-select_streams", "v",
                                "-show_entries", "stream=duration,width,height", "-of", "json", files[0]])
video, = json.loads(data)["streams"]
assert (video["width"], video["height"]) == (256, 160)
assert 0.8 < float(video["duration"]) < 2.5
print("PASS quit from pause, one readable MP4", video)
PY
