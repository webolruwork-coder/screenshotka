#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../../.."
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
swiftc -parse-as-library Sources/Screenshotka/{ScreenRecorder,ScreenCapturer,ImageStore,Settings,Annotation,Hotkey}.swift \
    Tests/Media/Live/Recording.swift -o "$work/ScreenshotkaCheckRecording"
"$work/ScreenshotkaCheckRecording" "$work"
