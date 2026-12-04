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
BRIDGE_NAME="VoiceCaptureBridge"
DIST_BRIDGE="$ROOT/dist/$BRIDGE_NAME.app"
TARGET_BRIDGE="/Applications/$BRIDGE_NAME.app"
LABEL="com.ivol.voicecapture.bridge"
LAUNCH_AGENT="$HOME/Library/LaunchAgents/$LABEL.plist"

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
if [[ ! -d "$DIST_BRIDGE" ]]; then
  echo "ERROR: сборка не дала $DIST_BRIDGE"
  exit 1
fi

echo "==> Установка в $TARGET"
# Сначала выгружаем агент: иначе KeepAlive поднимет старый мост после pkill.
launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
pkill -x "$APP_NAME" 2>/dev/null || true
pkill -f "$TARGET/Contents/MacOS/$APP_NAME" 2>/dev/null || true
pkill -x "$BRIDGE_NAME" 2>/dev/null || true
pkill -f "$TARGET_BRIDGE/Contents/MacOS/$BRIDGE_NAME" 2>/dev/null || true
sleep 0.5
rm -rf "$TARGET" "$TARGET_BRIDGE"
cp -R "$DIST_APP" "$TARGET"
cp -R "$DIST_BRIDGE" "$TARGET_BRIDGE"
xattr -dr com.apple.quarantine "$TARGET" 2>/dev/null || true
xattr -dr com.apple.quarantine "$TARGET_BRIDGE" 2>/dev/null || true

echo "==> Проверка подписи"
codesign --verify --deep --strict "$TARGET"
codesign --verify --deep --strict "$TARGET_BRIDGE"
echo "   подпись в порядке"

echo "==> LaunchAgent моста"
mkdir -p "$HOME/Library/Logs/VoiceCapture"
cat > "$LAUNCH_AGENT" <<AGENT_PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>$LABEL</string>
    <key>ProgramArguments</key>
    <array>
        <string>$TARGET_BRIDGE/Contents/MacOS/$BRIDGE_NAME</string>
    </array>
    <key>RunAtLoad</key>
    <true/>
    <!-- Перезапуск только при падении; нормальный выход из-за занятого замка не дёргаем. -->
    <key>KeepAlive</key>
    <dict>
        <key>SuccessfulExit</key>
        <false/>
    </dict>
    <key>ProcessType</key>
    <string>Background</string>
    <key>StandardOutPath</key>
    <string>$HOME/Library/Logs/VoiceCapture/bridge.out.log</string>
    <key>StandardErrorPath</key>
    <string>$HOME/Library/Logs/VoiceCapture/bridge.err.log</string>
</dict>
</plist>
AGENT_PLIST
launchctl bootstrap "gui/$(id -u)" "$LAUNCH_AGENT" 2>/dev/null || true

open -a "$TARGET"
echo "==> Готово: $TARGET и $TARGET_BRIDGE"
