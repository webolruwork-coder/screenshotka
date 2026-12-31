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
