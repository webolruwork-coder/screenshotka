#!/bin/bash
# Сборка и проверка текущей версии без смены номера и публикации.
set -euo pipefail
cd "$(dirname "$0")"
source ./sparkle.config
version="${SCREENSHOTKA_BUILD_VERSION:-$APP_VERSION}"
./build.sh
mkdir -p dist
stage="$(mktemp -d "$PWD/dist/.update.XXXXXXXX")"
trap 'rm -rf "$stage"' EXIT
zip="Screenshotka-$version.zip"
ditto -c -k --keepParent "build/Скриншотилка.app" "$stage/$zip"
Vendor/Sparkle/bin/generate_appcast "$stage" \
    --download-url-prefix "https://github.com/$SPARKLE_GITHUB_OWNER/$SPARKLE_GITHUB_REPO/releases/download/v$version/"
./verify-update.sh "$stage"
mv -f "$stage/$zip" "dist/$zip"
mv -f "$stage/appcast.xml" dist/appcast.xml
