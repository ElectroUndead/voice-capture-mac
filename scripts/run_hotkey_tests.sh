#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT="${TMPDIR:-/tmp}/vc_hotkey_tests"
swiftc -O \
  "$ROOT/Sources/VoiceCapture/HotkeyStateMachine.swift" \
  "$ROOT/scripts/hotkey_tests/main.swift" \
  -o "$OUT"
"$OUT"