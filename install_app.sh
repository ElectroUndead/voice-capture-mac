#!/usr/bin/env bash
#
# install_app.sh - собрать VoiceCapture и поставить его в /Applications.
#
# Делает то, что обычно набирают руками после сборки:
#   1) build_app.sh (whisper.cpp, release-сборка, упаковка, ad-hoc подпись)
#   2) заменяет /Applications/VoiceCapture.app собранным бандлом
#   3) проверяет подпись и запускает приложение оттуда
#
# Запуск: bash install_app.sh
#
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
APP_NAME="VoiceCapture"
DIST_APP="$ROOT/dist/$APP_NAME.app"
TARGET="/Applications/$APP_NAME.app"

if [[ ! -w /Applications ]]; then
  echo "ERROR: нет прав на запись в /Applications"
  exit 1
fi

echo "==> Сборка"
bash "$ROOT/build_app.sh"

if [[ ! -d "$DIST_APP" ]]; then
  echo "ERROR: сборка не дала $DIST_APP"
  exit 1
fi

echo "==> Установка в $TARGET"
pkill -x "$APP_NAME" 2>/dev/null || true
pkill -f "$TARGET/Contents/MacOS/$APP_NAME" 2>/dev/null || true
sleep 0.5
rm -rf "$TARGET"
cp -R "$DIST_APP" "$TARGET"
xattr -dr com.apple.quarantine "$TARGET" 2>/dev/null || true

echo "==> Проверка подписи"
codesign --verify --deep --strict "$TARGET"
echo "   подпись в порядке"

open -a "$TARGET"
echo "==> Готово: $TARGET"
