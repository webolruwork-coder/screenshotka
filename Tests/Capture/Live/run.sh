#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../../.."
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
swiftc -parse-as-library Sources/Screenshotka/{ScreenCapturer,Settings,Annotation,Hotkey}.swift Tests/Capture/Live/WindowCheck.swift -o "$work/check"
"$work/check"
