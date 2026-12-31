#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
swiftc Sources/Screenshotka/{ImageStore,Settings,Annotation,Hotkey}.swift Tests/Storage/main.swift -o "$work/check"
"$work/check"
