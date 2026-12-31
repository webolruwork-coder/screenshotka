#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
for suite in Editor Capture Storage Media Release; do
    "./$suite/run.sh"
done
