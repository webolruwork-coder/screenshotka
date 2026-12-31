#!/bin/bash
# Test publication failure paths on a throwaway copy; no GitHub or Keychain writes.
set -euo pipefail
cd "$(dirname "$0")/../.."
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
cp release.sh publish-github.sh sparkle.config make-dmg.sh "$work/"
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
echo "test build failed before packaging" >&2
exit 9
MOCK
chmod +x build.sh bin/gh
cp sparkle.config original
touch published
if ./publish-github.sh 1.0; then exit 1; fi
cmp original sparkle.config
rm published
for script in release.sh publish-github.sh; do
    if "./$script" 1.0; then exit 1; fi
    cmp original sparkle.config
done
test ! -e unexpected-gh-calls
mkdir -p build/Скриншотилка.app dist
cat > bin/create-dmg <<'MOCK'
#!/bin/bash
touch "${@: -2:1}"
exit 1
MOCK
chmod +x bin/create-dmg
if ./make-dmg.sh; then exit 1; fi
echo 'PASS Release: duplicate release, build failure, partial DMG'
