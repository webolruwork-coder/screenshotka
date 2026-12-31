#!/bin/bash
# ─────────────────────────────────────────────────────────────────────────────
#  Публикация на GitHub Releases «под ключ».
#
#  Предусловие (один раз):  gh auth login
#
#  Использование:
#     ./publish-github.sh            — опубликовать ТЕКУЩУЮ версию (фид заработает,
#                                      кнопка «Проверить обновления» перестанет
#                                      ошибаться и скажет «актуальная версия»)
#     ./publish-github.sh 1.1        — выпустить НОВУЮ версию 1.1 (бамп сборки +
#                                      друзья получат обновление)
#
#  Делает: подставляет твой GitHub-логин в sparkle.config (если там CHANGE_ME),
#  создаёт репозиторий (если нет), собирает, пакует, подписывает appcast,
#  создаёт релиз с ассетами и проверяет, что фид отдаёт 200.
# ─────────────────────────────────────────────────────────────────────────────
set -e
cd "$(dirname "$0")"

command -v gh >/dev/null || { echo "✗ Нет gh CLI. Установи: brew install gh"; exit 1; }
gh auth status >/dev/null 2>&1 || { echo "✗ Сначала авторизуйся: gh auth login"; exit 1; }

source ./sparkle.config

# 1. Автоподстановка GitHub-логина из авторизованной учётки
ME="$(gh api user --jq .login)"
if [ "$SPARKLE_GITHUB_OWNER" = "CHANGE_ME" ]; then
    echo "→ Подставляю владельца: $ME"
    /usr/bin/sed -i '' -E "s/^SPARKLE_GITHUB_OWNER=.*/SPARKLE_GITHUB_OWNER=\"$ME\"/" sparkle.config
    source ./sparkle.config
fi
REPO="$SPARKLE_GITHUB_OWNER/$SPARKLE_GITHUB_REPO"

# Тег опубликованной версии может использоваться уже установленными копиями.
TAG="v${1:-$APP_VERSION}"
if gh release view "$TAG" --repo "$REPO" >/dev/null 2>&1; then
    echo "Релиз $TAG уже опубликован." >&2
    exit 1
fi

# 2. Версия: с аргументом — бампим (новый апдейт), без — публикуем текущую как есть
if [ -n "$1" ]; then
    APP_VERSION="$1"
    APP_BUILD=$((APP_BUILD + 1))
    export SCREENSHOTKA_BUILD_VERSION="$APP_VERSION"
    export SCREENSHOTKA_BUILD_NUMBER="$APP_BUILD"
fi
echo "→ Репозиторий: $REPO · релиз $TAG (сборка $APP_BUILD)"

# 3. Создаём репозиторий, если его ещё нет
if ! gh repo view "$REPO" >/dev/null 2>&1; then
    echo "→ Создаю публичный репозиторий $REPO"
    gh repo create "$REPO" --public --description "Скриншотилка — снимки и запись экрана для macOS" >/dev/null
fi
# Релизам нужна хотя бы одна ветка/коммит — инициализируем пустой репозиторий README.
if ! gh api "repos/$REPO/commits" >/dev/null 2>&1; then
    echo "→ Инициализирую репозиторий (README)…"
    README_B64=$(printf '# Скриншотилка\n\nСнимки и запись экрана для macOS.\nГотовые сборки — во вкладке **Releases**. Обновления ставятся автоматически.' | base64 | tr -d '\n')
    gh api "repos/$REPO/contents/README.md" -X PUT \
        -f message="Initial commit" \
        -f content="$README_B64" >/dev/null
    sleep 2
fi

# Если релизы и исходники в одном репозитории, привязываем тег к собираемому коммиту.
TARGET=()
origin="$(git remote get-url origin 2>/dev/null || true)"
case "${origin%.git}" in
    "https://github.com/$REPO"|"git@github.com:$REPO"|"ssh://git@github.com/$REPO")
        inputs=(Sources Resources Vendor/Sparkle/Sparkle.framework sparkle.config build.sh)
        if [ -n "$(git status --porcelain -- "${inputs[@]}")" ]; then
            echo "Перед публикацией сохраните изменения исходников и ресурсов в Git." >&2
            exit 1
        fi
        head="$(git rev-parse HEAD)"
        gh api "repos/$REPO/commits/$head" >/dev/null
        if tag_head="$(gh api "repos/$REPO/commits/$TAG" --jq .sha 2>/dev/null)"; then
            if [ "$tag_head" != "$head" ]; then
                echo "Тег $TAG уже указывает на другой коммит." >&2
                exit 1
            fi
        fi
        TARGET=(--target "$head")
        ;;
esac

# 4. Сборка + упаковка + appcast (ссылки на ассеты этого релиза)
echo "→ Сборка…"; ./build.sh >/dev/null
DIST="dist"; rm -rf "$DIST"; mkdir -p "$DIST"
ZIP="$DIST/Screenshotka-$APP_VERSION.zip"
ditto -c -k --keepParent "build/Скриншотилка.app" "$ZIP"
Vendor/Sparkle/bin/generate_appcast "$DIST" \
    --download-url-prefix "https://github.com/$REPO/releases/download/$TAG/" >/dev/null
./verify-update.sh "$DIST"
echo "  ✓ $ZIP + $DIST/appcast.xml"

# Красивый установочный DMG (app → Applications). Делаем ПОСЛЕ appcast, чтобы он не
# попал в фид Sparkle — обновления идут через .zip, а .dmg это для первой установки.
DMG="$DIST/Screenshotka-$APP_VERSION.dmg"
if command -v create-dmg >/dev/null; then
    if ./make-dmg.sh >/dev/null 2>&1; then
        echo "  ✓ $DMG"
    else
        echo "  ⚠ DMG не собрался (пропускаю)"
        DMG=""
    fi
else
    echo "  ⚠ create-dmg не установлен — DMG пропущен (brew install create-dmg)"; DMG=""
fi

# 5. Публикация нового релиза.
echo "→ Публикую релиз $TAG…"
ASSETS=("$ZIP" "$DIST/appcast.xml")
[ -n "$DMG" ] && [ -f "$DMG" ] && ASSETS+=("$DMG")
gh release create "$TAG" "${ASSETS[@]}" "${TARGET[@]}" \
    --repo "$REPO" --title "$APP_VERSION" --notes "Скриншотилка $APP_VERSION" >/dev/null

if [ -n "$1" ]; then
    /usr/bin/sed -i '' -E "s/^APP_VERSION=.*/APP_VERSION=\"$APP_VERSION\"/" sparkle.config
    /usr/bin/sed -i '' -E "s/^APP_BUILD=.*/APP_BUILD=\"$APP_BUILD\"/" sparkle.config
fi

# Проверяем тот самый фид, который запросят установленные копии.
LIVE_FEED="$(mktemp)"
trap 'rm -f "$LIVE_FEED"' EXIT
for delay in 1 2 4 8; do
    if curl --fail --silent --show-error --location "$SPARKLE_FEED_URL" -o "$LIVE_FEED" &&
       cmp -s "$DIST/appcast.xml" "$LIVE_FEED"; then
        echo "Готово. Опубликованный appcast совпадает с файлом выпуска."
        exit 0
    fi
    sleep "$delay"
done
echo "Релиз создан, но проверка опубликованного appcast не прошла." >&2
exit 1
