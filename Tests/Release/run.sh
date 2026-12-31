#!/bin/bash
# Test publication failure paths on a throwaway copy; no GitHub or Keychain writes.
set -euo pipefail
cd "$(dirname "$0")/../.."
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
cp release.sh publish-github.sh package-update.sh verify-update.sh sparkle.config make-dmg.sh "$work/"
cd "$work"
mkdir bin
export PATH="$work/bin:$PATH"
cat > bin/gh <<'MOCK'
#!/bin/bash
case "$1 $2" in
'auth status'|'repo view') exit 0 ;;
'api user') echo test-owner ;;
'api repos/'*) echo '{}' ;;
'release view') test -e published ;;
*) echo "$@" >> unexpected-gh-calls; exit 1 ;;
esac
MOCK
cat > build.sh <<'MOCK'
#!/bin/bash
touch build-started
echo "test build failed before packaging" >&2
exit 9
MOCK
chmod +x build.sh bin/gh
cp sparkle.config original
touch published
if ./publish-github.sh 1.0; then exit 1; fi
cmp original sparkle.config
test ! -e build-started
rm published
for script in release.sh publish-github.sh; do
    if "./$script" 1.0; then exit 1; fi
    cmp original sparkle.config
    test -e build-started
    rm build-started
done
test ! -e unexpected-gh-calls
mkdir -p build/Скриншотилка.app dist
# A failed appcast generation must not remove the last good artifacts.
echo retained > dist/appcast.xml
cp dist/appcast.xml previous
mkdir -p Vendor/Sparkle/bin
printf '#!/bin/bash\nexit 0\n' > build.sh
printf '#!/bin/bash\ntouch attempted-feed\nexit 9\n' > Vendor/Sparkle/bin/generate_appcast
chmod +x Vendor/Sparkle/bin/generate_appcast
if ./release.sh 1.0; then exit 1; fi
test -e attempted-feed
cmp original sparkle.config
cmp previous dist/appcast.xml
cat > bin/create-dmg <<'MOCK'
#!/bin/bash
touch "${@: -2:1}"
exit 1
MOCK
chmod +x bin/create-dmg
if ./make-dmg.sh; then exit 1; fi
echo 'PASS Release: duplicate release, build failure, partial DMG'

# Verify a signed fixture without a development keychain. Extraction is stubbed:
# the sentinel proves a valid signature passed and a changed file was rejected first.
source ./sparkle.config
fixture="$work/fixture"
mkdir "$fixture"
archive="$fixture/Screenshotka-$APP_VERSION.zip"
printf 'sample' > "$archive"
swift -e '
    import CryptoKit
    import Foundation
    let privateKey = Curve25519.Signing.PrivateKey()
    let message = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))
    let signature = try privateKey.signature(for: message)
    print(privateKey.publicKey.rawRepresentation.base64EncodedString())
    print(signature.base64EncodedString())
' "$archive" > fixture-public
pub="$(head -1 fixture-public)"
sig="$(tail -1 fixture-public)"
printf '\nSPARKLE_PUBLIC_KEY="%s"\n' "$pub" >> sparkle.config
cat > "$fixture/appcast.xml" <<XML
<rss xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle"><channel><item>
<sparkle:version>$APP_BUILD</sparkle:version>
<sparkle:shortVersionString>$APP_VERSION</sparkle:shortVersionString>
<enclosure url="https://github.com/$SPARKLE_GITHUB_OWNER/$SPARKLE_GITHUB_REPO/releases/download/v$APP_VERSION/${archive##*/}" length="6" sparkle:edSignature="$sig"/>
</item></channel></rss>
XML
cat > bin/ditto <<'MOCK'
#!/bin/bash
touch extraction-started
exit 9
MOCK
chmod +x bin/ditto
if ./verify-update.sh "$fixture"; then exit 1; fi
test -e extraction-started
rm extraction-started
printf 'tamper' > "$archive"
if ./verify-update.sh "$fixture"; then exit 1; fi
test ! -e extraction-started
echo 'PASS Sparkle public-key verification precedes archive extraction'
