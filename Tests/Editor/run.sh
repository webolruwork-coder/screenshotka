#!/bin/bash
set -eu
cd "$(dirname "$0")/../.."
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
swiftc Sources/Screenshotka/{Annotation,EditorView,Theme}.swift Tests/Editor/main.swift -o "$work/check"
"$work/check"
swiftc Sources/Screenshotka/{Annotation,ColorPicker,EditorView,EditorWindowController,Hotkey,ImageStore,PreviewPanel,Settings,Theme}.swift Tests/Editor/Window/main.swift -o "$work/ScreenshotkaEditorWindowCheck"
"$work/ScreenshotkaEditorWindowCheck" "$work"
