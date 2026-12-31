#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
swiftc Sources/Screenshotka/{ScreenCapturer,SelectionOverlay,ScrollingCapture,HotkeyManager,Hotkey,HistoryPanel,PreviewPanel,ImageStore,Settings,Theme,Annotation}.swift \
    Tests/Capture/main.swift -o "$work/check"
"$work/check"
