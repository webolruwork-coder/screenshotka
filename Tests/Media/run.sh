#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
# Synthetic video and a test tone. No screen, camera, microphone or system clipboard access.
ffmpeg -v error -f lavfi -i testsrc2=size=128x96:rate=30 -f lavfi -i 'aevalsrc=0|0.25*sin(2*PI*440*t):s=48000' \
  -t 2 -c:v libx264 -pix_fmt yuv420p -g 15 -c:a aac "$work/input.mp4"
ffmpeg -v error -display_rotation 90 -i "$work/input.mp4" -map 0 -c copy "$work/portrait.mp4"
ffmpeg -v error -i "$work/input.mp4" -vn -c:a copy "$work/no-video.mp4"
swiftc -parse-as-library Sources/Screenshotka/{ScreenRecorder,ScreenCapturer,CameraBubble,VideoEditorWindowController,PreviewPanel,ImageStore,Settings,Annotation,Theme,Hotkey}.swift \
  Tests/Media/MediaChecks.swift -o "$work/check"
"$work/check" "$work"
