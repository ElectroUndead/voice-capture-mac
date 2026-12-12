#!/usr/bin/env bash
# Защита VoiceCapture от «тихого» отвала: процесс жив, а локальный сервер уже
# не отвечает. Запускается LaunchAgent раз в 30 секунд.
set -uo pipefail

LOG_DIR="$HOME/Library/Logs/VoiceCapture"
LOG="$LOG_DIR/watchdog.log"
mkdir -p "$LOG_DIR"
log() { printf '%s %s\n' "$(date '+%F %T')" "$*" >> "$LOG"; }

GUI_BIN="/Applications/VoiceCapture.app/Contents/MacOS/VoiceCapture"
BRIDGE_BIN="/Applications/VoiceCaptureBridge.app/Contents/MacOS/VoiceCaptureBridge"
GUI_LABEL="com.ivol.voicecapture.gui"
BRIDGE_LABEL="com.ivol.voicecapture.bridge"
UID_NUM="$(id -u)"

# При загрузке агента мост ещё успевает грузить модель: даём ему 15 секунд,
# иначе watchdog сразу перезапустит ещё стартующий процесс.
GRACE_STAMP="/tmp/voicecapture-watchdog-grace"
if [[ ! -f "$GRACE_STAMP" ]]; then
  touch "$GRACE_STAMP"
  sleep 15
fi

health() {
  curl -s -o /dev/null -w '%{http_code}' --max-time 3 "http://127.0.0.1:$1/health" 2>/dev/null || echo 000
}

# Мост должен жить всегда: если процесс пропал, launchd поднимет его сам.
if ! pgrep -f "$BRIDGE_BIN" >/dev/null 2>&1; then
  log "bridge process missing — kickstart"
  launchctl kickstart -k "gui/$UID_NUM/$BRIDGE_LABEL" >> "$LOG" 2>&1 || true
elif [[ "$(health 18099)" != "200" ]]; then
  log "bridge health not 200 — kickstart"
  launchctl kickstart -k "gui/$UID_NUM/$BRIDGE_LABEL" >> "$LOG" 2>&1 || true
fi

# GUI несёт Fn-переключение: если процесс пропал, поднимаем его сами.
if ! pgrep -f "$GUI_BIN" >/dev/null 2>&1; then
  log "gui process missing — kickstart"
  launchctl kickstart -k "gui/$UID_NUM/$GUI_LABEL" >> "$LOG" 2>&1 || true
elif [[ "$(health 8791)" != "200" ]]; then
  log "gui health not 200 — kickstart"
  launchctl kickstart -k "gui/$UID_NUM/$GUI_LABEL" >> "$LOG" 2>&1 || true
fi
