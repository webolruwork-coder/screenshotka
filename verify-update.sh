#!/bin/bash
# Проверить подготовленный ZIP и первую запись appcast перед публикацией.
set -euo pipefail
cd "$(dirname "$0")"
source ./sparkle.config
APP_VERSION="${SCREENSHOTKA_BUILD_VERSION:-$APP_VERSION}"
APP_BUILD="${SCREENSHOTKA_BUILD_NUMBER:-$APP_BUILD}"
dist="${1:-dist}"
zip="$dist/Screenshotka-$APP_VERSION.zip"
feed="$dist/appcast.xml"
namespace="http://www.andymatuschak.org/xml-namespaces/sparkle"
xml() { xmllint --nonet --xpath "string(/rss/channel/item[1]/$1)" "$feed"; }
sparkle_value() { xml "*[local-name()='$1' and namespace-uri()='$namespace']"; }
match() {
    if [ "$2" != "$3" ]; then
        echo "Ошибка проверки: $1" >&2
        exit 1
    fi
}
match "номер сборки в appcast" "$(sparkle_value version)" "$APP_BUILD"
match "версия в appcast" "$(sparkle_value shortVersionString)" "$APP_VERSION"
match "размер ZIP" "$(xml 'enclosure/@length')" "$(stat -f %z "$zip")"
match "адрес ZIP" "$(xml 'enclosure/@url')" "https://github.com/$SPARKLE_GITHUB_OWNER/$SPARKLE_GITHUB_REPO/releases/download/v$APP_VERSION/${zip##*/}"
match "ключ Sparkle" "$(Vendor/Sparkle/bin/generate_keys -p)" "$SPARKLE_PUBLIC_KEY"
signature="$(xml "enclosure/@*[local-name()='edSignature' and namespace-uri()='$namespace']")"
if [ -z "$signature" ]; then
    echo "В appcast отсутствует подпись архива." >&2
    exit 1
fi
Vendor/Sparkle/bin/sign_update --verify "$zip" "$signature"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
ditto -x -k "$zip" "$tmp"
app="$tmp/Скриншотилка.app"
info() { /usr/libexec/PlistBuddy -c "Print $1" "$app/Contents/Info.plist"; }
match "идентификатор приложения" "$(info CFBundleIdentifier)" com.local.screenshotka
match "версия приложения" "$(info CFBundleShortVersionString)" "$APP_VERSION"
match "номер сборки приложения" "$(info CFBundleVersion)" "$APP_BUILD"
match "ключ Sparkle в приложении" "$(info SUPublicEDKey)" "$SPARKLE_PUBLIC_KEY"
match "адрес обновлений" "$(info SUFeedURL)" "$SPARKLE_FEED_URL"
codesign --verify --deep --strict "$app"
codesign --verify -R="identifier \"com.local.screenshotka\" and certificate leaf = H\"$CODE_SIGN_CERT_SHA1\"" "$app"
echo "Проверен архив версии $APP_VERSION ($APP_BUILD)."
