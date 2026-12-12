#!/usr/bin/env bash
#
# install_app.sh - собрать VoiceCapture и поставить его в /Applications.
#
# Делает то, что обычно набирают руками после сборки:
#   1) build_app.sh (whisper.cpp, release-сборка, упаковка, ad-hoc подпись)
#   2) заменяет /Applications/VoiceCapture.app и VoiceCaptureBridge.app
#   3) ставит три LaunchAgent: GUI, мост и watchdog
#   4) проверяет подпись и поднимает всё через launchd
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
GUI_LABEL="com.ivol.voicecapture.gui"
BRIDGE_LABEL="com.ivol.voicecapture.bridge"
WATCHDOG_LABEL="com.ivol.voicecapture.watchdog"
LOG_DIR="$HOME/Library/Logs/VoiceCapture"
AGENT_DIR="$HOME/Library/LaunchAgents"
WATCHDOG_SOURCE="$ROOT/scripts/watchdog.sh"
WATCHDOG_TARGET="$HOME/Library/Application Support/VoiceCapture/watchdog.sh"

if [[ ! -w /Applications ]]; then
  echo "ERROR: нет прав на запись в /Applications"
  exit 1
fi

echo "==> Сборка"
bash "$ROOT/build_app.sh"

for bundle in "$DIST_APP" "$DIST_BRIDGE"; do
  if [[ ! -d "$bundle" ]]; then
    echo "ERROR: сборка не дала $bundle"
    exit 1
  fi
done

mkdir -p "$LOG_DIR" "$AGENT_DIR" "$(dirname "$WATCHDOG_TARGET")"

echo "==> Выгрузка агентов"
# Сначала выгружаем агентов: иначе KeepAlive поднимет старые процессы после pkill.
for LABEL in "$WATCHDOG_LABEL" "$GUI_LABEL" "$BRIDGE_LABEL"; do
  launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
done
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

cp "$WATCHDOG_SOURCE" "$WATCHDOG_TARGET"
chmod +x "$WATCHDOG_TARGET"

echo "==> LaunchAgent GUI"
cat > "$AGENT_DIR/$GUI_LABEL.plist" <<GUI_PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>$GUI_LABEL</string>
    <key>ProgramArguments</key>
    <array>
        <string>$TARGET/Contents/MacOS/$APP_NAME</string>
    </array>
    <key>RunAtLoad</key>
    <true/>
    <!-- Перезапуск всегда, в т.ч. после нормального выхода: GUI несёт Fn-переключение. -->
    <key>KeepAlive</key>
    <dict>
        <key>SuccessfulExit</key>
        <true/>
    </dict>
    <key>ProcessType</key>
    <string>Interactive</string>
    <key>StandardOutPath</key>
    <string>$LOG_DIR/gui.out.log</string>
    <key>StandardErrorPath</key>
    <string>$LOG_DIR/gui.err.log</string>
</dict>
</plist>
GUI_PLIST

echo "==> LaunchAgent моста"
cat > "$AGENT_DIR/$BRIDGE_LABEL.plist" <<BRIDGE_PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>$BRIDGE_LABEL</string>
    <key>ProgramArguments</key>
    <array>
        <string>$TARGET_BRIDGE/Contents/MacOS/$BRIDGE_NAME</string>
    </array>
    <key>RunAtLoad</key>
    <true/>
    <key>KeepAlive</key>
    <dict>
        <key>SuccessfulExit</key>
        <false/>
    </dict>
    <key>ProcessType</key>
    <string>Background</string>
    <key>StandardOutPath</key>
    <string>$LOG_DIR/bridge.out.log</string>
    <key>StandardErrorPath</key>
    <string>$LOG_DIR/bridge.err.log</string>
</dict>
</plist>
BRIDGE_PLIST

echo "==> LaunchAgent watchdog"
cat > "$AGENT_DIR/$WATCHDOG_LABEL.plist" <<WATCHDOG_PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>$WATCHDOG_LABEL</string>
    <key>ProgramArguments</key>
    <array>
        <string>/bin/bash</string>
        <string>$WATCHDOG_TARGET</string>
    </array>
    <key>RunAtLoad</key>
    <true/>
    <key>StartInterval</key>
    <integer>30</integer>
    <key>StandardOutPath</key>
    <string>$LOG_DIR/watchdog.out.log</string>
    <key>StandardErrorPath</key>
    <string>$LOG_DIR/watchdog.err.log</string>
</dict>
</plist>
WATCHDOG_PLIST

for LABEL in "$GUI_LABEL" "$BRIDGE_LABEL" "$WATCHDOG_LABEL"; do
  launchctl bootstrap "gui/$(id -u)" "$AGENT_DIR/$LABEL.plist" 2>/dev/null || true
done

echo "==> Готово: $TARGET и $TARGET_BRIDGE"
