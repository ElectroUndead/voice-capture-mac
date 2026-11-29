# VoiceCapture Hotkey Reliability Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Make the VoiceCapture ⌘E hold-to-talk monitor self-healing and observable, with executable assertions proving the state machine and recovery policy.

**Architecture:** Extract pure `HotkeyStateMachine` and `HotkeyRecoveryPolicy` types into the executable target, test them with a `swiftc`-compiled assertion harness (no XCTest — the Mac has CLT only), then wire `GlobalHotkeyMonitor` to read fresh `CGEventSource` state on every event and run a 10-second watchdog. Add `VCLog` (`os.Logger`) and a secret-free diagnostics report copied from the menu bar.

**Tech Stack:** Swift 5.9, SwiftPM, `swiftc` assertion harness, CoreGraphics (`CGEventSource`, `CGEvent.tapIsEnabled`), `os.Logger`, AppKit menu bar.

**Spec:** `docs/superpowers/specs/2026-11-29-voicecapture-hotkey-reliability-design.md`

## Global Constraints

- macOS 14+, `swift-tools-version:5.9`; no new package dependencies.
- XCTest is unavailable (Command Line Tools only). Run logic tests with `bash scripts/run_hotkey_tests.sh`, which compiles `scripts/hotkey_tests/main.swift` together with the pure source files and exits non-zero on a failed assertion.
- Work on branch `fix/hotkey-reliability` from clean `main` (`3f9a3cd`); one atomic commit per task.
- Run the harness after every task; run `swift build` after tasks that touch app code.
- Diagnostics output must never contain API keys, tokens, or `oc_sk_`/`sk-` strings.
- Do not install into `/Applications` or replace the running app without explicit approval.
- Do not touch transcription, history storage, or the Windows question in this plan.

## Review Focus

- Missed `keyUp`: combo must still release — Task 1 `test_release_uses_modifiers_captured_at_press`.
- Option/Shift released together with ⌘E: `shouldTranslate`/`asTodo` must come from press time — Task 1 `test_release_uses_modifiers_captured_at_press`.
- Tap disabled by timeout three times in 60 s: recreate, not merely re-enable — Task 2 `test_recreate_after_three_recent_disables`.
- Tap creation/recreation fails: monitor must fall back to polling and diagnostics must say so — Task 1 `test_diagnostics_render`, Task 4 wiring.
- Diagnostics copied from the menu must not leak secrets — Task 5 `test_report_has_no_secret_material`.

---

### Task 1: Pure hotkey state machine and assertion harness

**Files:**
- Create: `Sources/VoiceCapture/HotkeyStateMachine.swift`
- Create: `scripts/hotkey_tests/main.swift`
- Create: `scripts/run_hotkey_tests.sh`

**Interfaces:**
- Consumes: nothing.
- Produces:
  - `struct HotkeyConfiguration { let keyCode: Int; let requiresCommand, requiresControl, requiresOption, requiresShift: Bool }`
  - `struct HotkeySnapshot { let flags: CGEventFlags; let keyHeld: Bool }`
  - `enum HotkeyTransition: Equatable { case press(translationModifier: Bool, todoModifier: Bool), release(shouldTranslate: Bool, asTodo: Bool), translationChanged(Bool), todoChanged(Bool) }`
  - `struct HotkeyStateMachine { init(configuration: HotkeyConfiguration); var configuration: HotkeyConfiguration { get set }; mutating func reduce(_ snapshot: HotkeySnapshot) -> [HotkeyTransition]; mutating func reset() }`
  - `enum HotkeyMonitorMode: String { case stopped, tap, polling }`
  - `struct HotkeyMonitorDiagnostics { var mode: HotkeyMonitorMode; var tapEnabled: Bool; var generation: Int; var recoveryCount: Int; var lastError: String?; func render() -> String }`
  - Harness convention: top-level `var failures: [String] = []`, helper `expect(_ condition: Bool, _ message: String)`, functions named `test_*`, final `exit(failures.isEmpty ? 0 : 1)`.

- [ ] **Step 1: Write the failing assertions and runner**

`scripts/hotkey_tests/main.swift`:

```swift
import CoreGraphics
import Darwin

var failures: [String] = []
func expect(_ condition: Bool, _ message: String) {
    if !condition { failures.append(message) }
}

private func config(keyCode: Int = 14) -> HotkeyConfiguration {
    HotkeyConfiguration(keyCode: keyCode, requiresCommand: true,
                        requiresControl: false, requiresOption: false, requiresShift: false)
}

func test_press_when_modifiers_and_key_held() {
    var sm = HotkeyStateMachine(configuration: config())
    expect(sm.reduce(HotkeySnapshot(flags: .maskCommand, keyHeld: true))
            == [.press(translationModifier: false, todoModifier: false)], "press")
}

func test_release_uses_modifiers_captured_at_press() {
    var sm = HotkeyStateMachine(configuration: config())
    _ = sm.reduce(HotkeySnapshot(flags: [.maskCommand, .maskAlternate], keyHeld: true))
    expect(sm.reduce(HotkeySnapshot(flags: [], keyHeld: false))
            == [.release(shouldTranslate: true, asTodo: false),
                .translationChanged(false), .todoChanged(false)], "release modifiers")
}

func test_repeated_key_down_does_not_press_twice() {
    var sm = HotkeyStateMachine(configuration: config())
    _ = sm.reduce(HotkeySnapshot(flags: .maskCommand, keyHeld: true))
    expect(sm.reduce(HotkeySnapshot(flags: .maskCommand, keyHeld: true)).isEmpty, "no double press")
}

func test_missing_required_key_does_not_press() {
    var sm = HotkeyStateMachine(configuration: config())
    expect(sm.reduce(HotkeySnapshot(flags: .maskCommand, keyHeld: false)).isEmpty, "key required")
}

func test_diagnostics_render() {
    let d = HotkeyMonitorDiagnostics(mode: .polling, tapEnabled: false,
                                     generation: 2, recoveryCount: 1,
                                     lastError: "tap unavailable")
    let s = d.render()
    expect(s.contains("mode=polling") && s.contains("recovery=1"), "diagnostics fields")
    expect(!s.localizedCaseInsensitiveContains("api"), "diagnostics no secrets")
}

test_press_when_modifiers_and_key_held()
test_release_uses_modifiers_captured_at_press()
test_repeated_key_down_does_not_press_twice()
test_missing_required_key_does_not_press()
test_diagnostics_render()

if failures.isEmpty {
    print("HOTKEY TESTS: PASS")
} else {
    failures.forEach { print("FAIL: \($0)") }
    print("HOTKEY TESTS: \(failures.count) FAILED")
    exit(1)
}
```

`scripts/run_hotkey_tests.sh` (start with only the state-machine file; later tasks append their files):

```bash
#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT="${TMPDIR:-/tmp}/vc_hotkey_tests"
swiftc -O \
  "$ROOT/Sources/VoiceCapture/HotkeyStateMachine.swift" \
  "$ROOT/scripts/hotkey_tests/main.swift" \
  -o "$OUT"
"$OUT"
```

- [ ] **Step 2: Run the harness to verify it fails**

Run: `bash scripts/run_hotkey_tests.sh`
Expected: compile failure — `cannot find type 'HotkeyConfiguration' in scope`.

- [ ] **Step 3: Implement the types**

In `HotkeyStateMachine.swift`:
- `comboSatisfied` requires at least one required modifier, every required modifier present, and `configuration.keyCode < 0 || snapshot.keyHeld`.
- `optionHeld = !configuration.requiresOption && flags.contains(.maskAlternate)`; `shiftHeld` analogous.
- On transition from inactive to active: set state, return `[.press(...)]`.
- While active and still pressed: emit only changed modifier transitions.
- On release: emit `.release(shouldTranslate: savedTranslation, asTodo: savedTodo)`, then `.translationChanged(false)`, `.todoChanged(false)`; clear state.
- `render()` formats one line containing `mode=<rawValue>`, `tap=<bool>`, `gen=<int>`, `recovery=<int>` and optional `error=...`.

- [ ] **Step 4: Run the harness to verify it passes**

Run: `bash scripts/run_hotkey_tests.sh`
Expected: `HOTKEY TESTS: PASS`.

- [ ] **Step 5: Commit**

```bash
git add Sources/VoiceCapture/HotkeyStateMachine.swift scripts/hotkey_tests/main.swift scripts/run_hotkey_tests.sh
git commit -m "test: pin hotkey state machine and diagnostics rendering"
```

---

### Task 2: Recovery policy

**Files:**
- Create: `Sources/VoiceCapture/HotkeyRecoveryPolicy.swift`
- Modify: `scripts/hotkey_tests/main.swift`, `scripts/run_hotkey_tests.sh`

**Interfaces:**
- Consumes: harness convention from Task 1.
- Produces:
  - `enum HotkeyRecoveryAction: Equatable { case none, reenable, recreate, fallbackToPolling }`
  - `struct HotkeyRecoveryPolicy { let disabledWindow: TimeInterval; let recreateThreshold: Int; init(disabledWindow: TimeInterval = 60, recreateThreshold: Int = 3); func action(tapEnabled: Bool, disabledEvents: [Date], now: Date) -> HotkeyRecoveryAction }`

- [ ] **Step 1: Add failing assertions**

Append four `test_*` functions and calls:
- `test_reenable_when_tap_disabled`: `action(tapEnabled: false, disabledEvents: [], now: Date()) == .reenable`.
- `test_recreate_after_three_recent_disables`: three events at `now`, `now-10`, `now-20` → `.recreate`.
- `test_old_disables_do_not_trigger_recreate`: three events older than 120 s → `.none`.
- `test_no_action_when_healthy`: enabled, no events → `.none`.

- [ ] **Step 2: Run the harness to verify it fails**

Run: `bash scripts/run_hotkey_tests.sh`
Expected: compile failure — `cannot find type 'HotkeyRecoveryAction' in scope`.

- [ ] **Step 3: Implement the policy**

Filter `disabledEvents` to `now.timeIntervalSince($0) <= disabledWindow`; return `.reenable` when `tapEnabled == false`, else `.recreate` when recent count reaches `recreateThreshold`, else `.none`. `.fallbackToPolling` is produced by the monitor, not by the policy. Append `HotkeyRecoveryPolicy.swift` to the runner.

- [ ] **Step 4: Run the harness to verify it passes**

Run: `bash scripts/run_hotkey_tests.sh`
Expected: `HOTKEY TESTS: PASS`.

- [ ] **Step 5: Commit**

```bash
git add Sources/VoiceCapture/HotkeyRecoveryPolicy.swift scripts/hotkey_tests/main.swift scripts/run_hotkey_tests.sh
git commit -m "test: decide hotkey tap recovery from disabled-event history"
```

---

### Task 3: Unified logger

**Files:**
- Create: `Sources/VoiceCapture/VCLog.swift`
- Modify: `scripts/hotkey_tests/main.swift`, `scripts/run_hotkey_tests.sh`

**Interfaces:**
- Consumes: nothing.
- Produces: `enum VCLog { static let subsystem: String; static let app, hotkey, audio, recognition: Logger }`

- [ ] **Step 1: Add a failing assertion**

Append `test_log_subsystem`: `expect(VCLog.subsystem == "com.ivol.voicecapture", "log subsystem")`.

- [ ] **Step 2: Run the harness to verify it fails**

Run: `bash scripts/run_hotkey_tests.sh`
Expected: compile failure — `cannot find enum 'VCLog' in scope`.

- [ ] **Step 3: Implement `VCLog`**

Import `OSLog`; define `subsystem` constant and four `Logger(subsystem:category:)` values with categories `app`, `hotkey`, `audio`, `recognition`. Append `VCLog.swift` to the runner.

- [ ] **Step 4: Run the harness to verify it passes**

Run: `bash scripts/run_hotkey_tests.sh`
Expected: `HOTKEY TESTS: PASS`.

- [ ] **Step 5: Commit**

```bash
git add Sources/VoiceCapture/VCLog.swift scripts/hotkey_tests/main.swift scripts/run_hotkey_tests.sh
git commit -m "chore: add unified os.Logger categories for VoiceCapture"
```

---

### Task 4: Wire the monitor to fresh state and the watchdog

**Files:**
- Modify: `Sources/VoiceCapture/GlobalHotkeyMonitor.swift`

**Interfaces:**
- Consumes: `HotkeyStateMachine`, `HotkeySnapshot`, `HotkeyTransition`, `HotkeyMonitorDiagnostics`, `HotkeyRecoveryPolicy`, `HotkeyRecoveryAction`, `VCLog`.
- Produces: `var GlobalHotkeyMonitor.diagnosticSummary: String` and the changed runtime behavior of `start()`, `stop()`.

- [ ] **Step 1: Add the wiring**

- Add properties: `stateMachine`, `watchdogTimer: Timer?`, `disabledEvents: [Date]`, `generation: Int`, `mode: HotkeyMonitorMode`, `recoveryCount: Int`, `lastError: String?`.
- `startEventTap()` sets `mode = .tap`, increments `generation`, resets the state machine, and starts the watchdog after the tap is enabled.
- `handleTapEvent` and `poll()` build `HotkeySnapshot` from `CGEventSource.flagsState(.combinedSessionState)` and `CGEventSource.keyState(.combinedSessionState, key:)` on every event; dispatch through the state machine and invoke existing callbacks for each transition. Keep a generation guard so queued events after `stop()` are ignored.
- On `.tapDisabledByTimeout`/`.tapDisabledByUserInput`: append `Date()`, call `VCLog.hotkey`, then apply `HotkeyRecoveryPolicy.action`; `.reenable` calls `CGEvent.tapEnable`, `.recreate` tears down and calls `startEventTap()`.
- Watchdog every 10 s: call `CGEvent.tapIsEnabled(tap:)`; prune `disabledEvents` older than 60 s; apply the same policy. If `startEventTap()` fails after a recreate, stop the tap, set `mode = .polling`, call `startPolling()`, increment `recoveryCount`, and log.
- Replace `NSLog` in this file with `VCLog.hotkey`; expose `diagnosticSummary` from `HotkeyMonitorDiagnostics.render()`.

- [ ] **Step 2: Verify harness and build**

Run: `bash scripts/run_hotkey_tests.sh && swift build`
Expected: harness passes, clean build.

- [ ] **Step 3: Verify app bundle builds**

Run: `bash build_app.sh`
Expected: `dist/VoiceCapture.app` produced with no compile errors. Do not run `install_app.sh` yet.

- [ ] **Step 4: Commit**

```bash
git add Sources/VoiceCapture/GlobalHotkeyMonitor.swift
git commit -m "fix: self-heal hotkey tap and read fresh modifier state"
```

---

### Task 5: Copy-diagnostics menu item

**Files:**
- Create: `Sources/VoiceCapture/DiagnosticReport.swift`
- Modify: `scripts/hotkey_tests/main.swift`, `scripts/run_hotkey_tests.sh`
- Modify: `Sources/VoiceCapture/AppDelegate.swift:171-258`

**Interfaces:**
- Consumes: `hotkeys.diagnosticSummary`, `settings.hotkeyDisplayName`, `history`, existing `ClipboardManager` and `StatusController`.
- Produces: `enum DiagnosticReport { static func render(version: String, bundleID: String, macOS: String, axTrusted: Bool, micGranted: Bool, inputDevice: String, hotkey: String, monitor: String, backend: String, historyCount: Int, lastRecognition: String?) -> String }` and `@objc func copyDiagnostics()` on `AppDelegate`.

- [ ] **Step 1: Add failing assertions**

Append two functions/calls:
- `test_report_contains_key_fields`: render with version `3.9.1`, hotkey `⌘E`, historyCount `69`; expect the string contains `VoiceCapture 3.9.1`, `hotkey=⌘E`, `history=69`.
- `test_report_has_no_secret_material`: expect no `api` (case-insensitive), `oc_sk_`, or `sk-`.

- [ ] **Step 2: Run the harness to verify it fails**

Run: `bash scripts/run_hotkey_tests.sh`
Expected: compile failure — `cannot find enum 'DiagnosticReport' in scope`.

- [ ] **Step 3: Implement `DiagnosticReport.render`**

Format one labelled line per field. Never accept or emit key material; the signature has no key parameter. Use `yes`/`no` for booleans and `last=none` when `lastRecognition == nil`. Append `DiagnosticReport.swift` to the runner.

- [ ] **Step 4: Run the harness to verify it passes**

Run: `bash scripts/run_hotkey_tests.sh`
Expected: `HOTKEY TESTS: PASS`.

- [ ] **Step 5: Add the menu action**

In `menuNeedsUpdate`, insert before «Перезапустить»: `NSMenuItem(title: "Скопировать диагностику", action: #selector(copyDiagnostics), keyEquivalent: "")` with `item.target = self`.
Implement `copyDiagnostics()` to gather version/bundle/macOS, `AXIsProcessTrusted()`, `AVCaptureDevice.authorizationStatus(for: .audio)`, default input device name, `settings.hotkeyDisplayName`, `hotkeys.diagnosticSummary`, `String(describing: settings.backend)`, `history.totalCount` and `history.entries.first?.date`; call `DiagnosticReport.render`, then `clipboard.copy(report)` and `statusUI.show(.done("Диагностика скопирована"))`.

- [ ] **Step 6: Verify and commit**

Run: `bash scripts/run_hotkey_tests.sh && swift build`
Expected: harness passes, clean build.

```bash
git add Sources/VoiceCapture/DiagnosticReport.swift scripts/hotkey_tests/main.swift scripts/run_hotkey_tests.sh Sources/VoiceCapture/AppDelegate.swift
git commit -m "feat: copy secret-free VoiceCapture diagnostics from menu bar"
```