#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT="${TMPDIR:-/tmp}/vc_hotkey_tests"
swiftc -O \
  "$ROOT/Sources/VoiceCapture/HotkeyStateMachine.swift" \
  "$ROOT/Sources/VoiceCapture/HotkeyRecoveryPolicy.swift" \
  "$ROOT/Sources/VoiceCapture/VCLog.swift" \
  "$ROOT/Sources/VoiceCapture/DiagnosticReport.swift" \
  "$ROOT/Sources/VoiceCapture/HistoryMenuSupport.swift" \
  "$ROOT/Sources/VoiceCapture/ErrorGuidance.swift" \
  "$ROOT/Sources/VoiceCapture/LongRecordingPrompt.swift" \
  "$ROOT/Sources/VoiceCapture/FirstRunHint.swift" \
  "$ROOT/Sources/VoiceCapture/LiveTextTail.swift" \
  "$ROOT/Sources/VoiceCapture/StreamingTextStyle.swift" \
  "$ROOT/Sources/VoiceCapture/StreamingMotion.swift" \
  "$ROOT/Sources/VoiceCapture/SilenceGate.swift" \
  "$ROOT/Sources/VoiceCapture/HallucinationFilter.swift" \
  "$ROOT/Sources/VoiceCapture/HotkeyEventFilter.swift" \
  "$ROOT/Sources/VoiceCapture/UxFollowupSupport.swift" \
  "$ROOT/Sources/VoiceCapture/HotkeyEventSnapshot.swift" \
  "$ROOT/Sources/VoiceCapture/LocalServerCompat.swift" \
  "$ROOT/Sources/VoiceCapture/SingleInstancePolicy.swift" \
  "$ROOT/Sources/VoiceCapture/FnTap.swift" \
  "$ROOT/Sources/VoiceCapture/FnSettingsAccess.swift" \
  "$ROOT/Sources/VoiceCapture/FnSettingsSnapshot.swift" \
  "$ROOT/Sources/VoiceCapture/SystemFnAction.swift" \
  "$ROOT/Sources/VoiceCapture/IndicatorPreference.swift" \
  "$ROOT/Sources/VoiceCapture/SystemLanguageIndicator.swift" \
  "$ROOT/scripts/hotkey_tests/fn_layout_tests.swift" \
  "$ROOT/scripts/hotkey_tests/main.swift" \
  -framework AppKit \
  -o "$OUT"
"$OUT"
