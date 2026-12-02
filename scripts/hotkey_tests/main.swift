import AppKit
import CoreGraphics
import Darwin
import Foundation

var failures: [String] = []
func expect(_ condition: Bool, _ message: String) {
    if !condition { failures.append(message) }
}

private func config(keyCode: Int = 14) -> HotkeyConfiguration {
    HotkeyConfiguration(keyCode: keyCode, requiresCommand: true,
                        requiresControl: false, requiresOption: false, requiresShift: false)
}

func test_report_contains_key_fields() {
    let report = DiagnosticReport.render(
        version: "3.9.1",
        bundleID: "com.ivol.voicecapture",
        macOS: "15.0",
        axTrusted: true,
        micGranted: false,
        inputDevice: "MacBook Pro Microphone",
        hotkey: "⌘E",
        monitor: "mode=tap tap=true gen=1 recovery=0",
        backend: "fluidAudio",
        historyCount: 69,
        lastRecognition: nil
    )
    expect(report.contains("VoiceCapture 3.9.1"), "report contains version")
    expect(report.contains("hotkey=⌘E"), "report contains hotkey")
    expect(report.contains("history=69"), "report contains history count")
    expect(report.contains("ax=yes") && report.contains("mic=no"), "report formats booleans as yes/no")
    expect(report.contains("last=none"), "report formats nil lastRecognition as last=none")
}

func test_report_has_no_secret_material() {
    let report = DiagnosticReport.render(
        version: "3.9.1",
        bundleID: "com.ivol.voicecapture",
        macOS: "15.0",
        axTrusted: true,
        micGranted: true,
        inputDevice: "Built-in",
        hotkey: "⌘E",
        monitor: "mode=tap tap=true gen=1 recovery=0",
        backend: "fluidAudio",
        historyCount: 0,
        lastRecognition: "2026-11-29T21:00:00Z"
    )
    expect(!report.localizedCaseInsensitiveContains("api"), "report has no api")
    expect(!report.contains("oc_sk_"), "report has no oc_sk_")
    expect(!report.contains("sk-"), "report has no sk-")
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

func test_reenable_when_tap_disabled() {
    let action: HotkeyRecoveryAction = HotkeyRecoveryPolicy().action(
        tapEnabled: false, disabledEvents: [], now: Date())
    expect(action == .reenable, "reenable when tap disabled")
}

func test_recreate_after_three_recent_disables() {
    let now = Date()
    let events = [now, now.addingTimeInterval(-10), now.addingTimeInterval(-20)]
    let action: HotkeyRecoveryAction = HotkeyRecoveryPolicy().action(
        tapEnabled: true, disabledEvents: events, now: now)
    expect(action == .recreate, "recreate after three recent disables")
}

func test_recreate_after_three_recent_disables_when_tap_disabled() {
    let now = Date()
    let events = [now, now.addingTimeInterval(-10), now.addingTimeInterval(-20)]
    let action: HotkeyRecoveryAction = HotkeyRecoveryPolicy().action(
        tapEnabled: false, disabledEvents: events, now: now)
    expect(action == .recreate, "recreate after three recent disables even when tap disabled")
}

func test_old_disables_do_not_trigger_recreate() {
    let now = Date()
    let events = [now.addingTimeInterval(-121), now.addingTimeInterval(-122),
                  now.addingTimeInterval(-123)]
    let action: HotkeyRecoveryAction = HotkeyRecoveryPolicy().action(
        tapEnabled: true, disabledEvents: events, now: now)
    expect(action == .none, "old disables do not trigger recreate")
}

func test_no_action_when_healthy() {
    let action: HotkeyRecoveryAction = HotkeyRecoveryPolicy().action(
        tapEnabled: true, disabledEvents: [], now: Date())
    expect(action == .none, "no action when healthy")
}

func test_log_subsystem() {
    expect(VCLog.subsystem == "com.ivol.voicecapture", "log subsystem")
}

test_press_when_modifiers_and_key_held()
test_release_uses_modifiers_captured_at_press()
test_repeated_key_down_does_not_press_twice()
test_missing_required_key_does_not_press()
test_diagnostics_render()
test_reenable_when_tap_disabled()
test_recreate_after_three_recent_disables()
test_recreate_after_three_recent_disables_when_tap_disabled()
test_old_disables_do_not_trigger_recreate()
test_no_action_when_healthy()
test_log_subsystem()
test_report_contains_key_fields()
test_report_has_no_secret_material()


func test_history_menu_picks_newest_entry() {
    expect(HistoryMenuSupport.lastText(["newest", "older"]) == "newest", "newest history entry")
    expect(HistoryMenuSupport.lastText([]) == nil, "empty history")
}

test_history_menu_picks_newest_entry()
func test_long_recording_prompt_threshold() {
    expect(!LongRecordingPrompt.shouldConfirm(seconds: 30.0), "30s no confirm")
    expect(LongRecordingPrompt.shouldConfirm(seconds: 30.1), "30.1s confirm")
    expect(!LongRecordingPrompt.shouldConfirm(seconds: 10.0), "10s no confirm")
}

test_long_recording_prompt_threshold()

func test_error_guidance_is_short_and_actionable() {
    expect(ErrorGuidance.message("Не удалось начать запись") == "Запись не началась → Диагностика", "start error hint")
    expect(ErrorGuidance.message("Тишина — ничего не сказано") == "Тишина → Повторите", "silence hint")
    expect(ErrorGuidance.message("Сначала скачайте Fluid Speech Pro в настройках") == "Нет модели → Настройки", "model hint")
    expect(ErrorGuidance.message("Распознавание зависло — попробуйте снова") == "Зависло → Повторите", "timeout hint")
    expect(ErrorGuidance.message("Неизвестная ошибка") == "Неизвестная ошибка", "unknown unchanged")
}

test_error_guidance_is_short_and_actionable()

func test_first_run_hint() {
    expect(FirstRunHint.message(hotkey: "⌘E") == "⌘E: зажмите → говорите → отпустите", "first run hint")
}

test_first_run_hint()

func test_live_text_tail() {
    expect(LiveTextTail.displayText("") == "Слушаю…", "empty hint")
    expect(LiveTextTail.displayText("a") == "a …", "short tail marker")
    let six = LiveTextTail.displayText("a\nb\nc\nd\ne\nf")
    expect(six.hasPrefix("…\n"), "truncated prefix")
    expect(six.hasSuffix(" …"), "live suffix")
    expect(six.contains("c\nd\ne\nf"), "last four lines")
}

test_live_text_tail()


func test_streaming_motion_settings() {
    expect(StreamingMotion.shouldAnimate(reduceMotion: false), "motion enabled")
    expect(!StreamingMotion.shouldAnimate(reduceMotion: true), "reduce motion")
    expect(StreamingMotion.appearanceDuration == 0.12, "appearance duration")
    expect(StreamingMotion.heightDuration == 0.10, "height duration")
    expect(StreamingMotion.pulseDuration == 1.2, "pulse duration")
}

test_streaming_motion_settings()

func test_silence_gate_uses_raw_levels() {
    expect(SilenceGate.isSilent(sampleCount: 1600, rawRMS: 0.001, rawPeak: 0.01), "short clip")
    expect(SilenceGate.isSilent(sampleCount: 20000, rawRMS: 0.0001, rawPeak: 0.01), "raw rms floor")
    expect(SilenceGate.isSilent(sampleCount: 20000, rawRMS: 0.001, rawPeak: 0.0005), "raw peak floor")
    expect(!SilenceGate.isSilent(sampleCount: 32000, rawRMS: 0.002, rawPeak: 0.01), "real speech passes")
    expect(SilenceGate.isSilent(sampleCount: 32000, rawRMS: 0.0002, rawPeak: 0.003), "boundary")
}

test_silence_gate_uses_raw_levels()



func test_ux_followup_pure_helpers() {
    expect(HistoryCycle.nextIndex(current: nil, count: 3) == 2, "history starts at newest")
    expect(HistoryCycle.nextIndex(current: 2, count: 3) == 1, "history steps back")
    expect(HistoryCycle.nextIndex(current: 0, count: 3) == 2, "history wraps")
    expect(HistoryCycle.nextIndex(current: nil, count: 0) == nil, "empty history")
    expect(UsageGuide.text.contains("зажмите"), "usage guide has hold step")
    expect(UsageGuide.text.contains("отпустите"), "usage guide has release step")
    expect(
        MenuModeLabel.title(base: "Запись", targetName: "English", todoEnabled: true)
            == "Запись · ⌥ перевод → English · ⇧ todo",
        "mode label with todo")
    expect(
        MenuModeLabel.title(base: "Запись", targetName: "English", todoEnabled: false)
            == "Запись · ⌥ перевод → English",
        "mode label without todo")
    expect(BusyNotice.message == "Ещё обрабатываю → Подождите", "busy notice")
    expect(
        MicrophoneMenuSupport.title(name: "MacBook Air Microphone", uid: "dev1", selectedUID: "dev1")
            .hasPrefix("✓ "),
        "selected microphone")
    expect(
        !MicrophoneMenuSupport.title(name: "MacBook Air Microphone", uid: "dev1", selectedUID: "")
            .hasPrefix("✓ "),
        "default microphone")
}

test_ux_followup_pure_helpers()


func test_live_text_muted_markers() {
    expect(LiveTextTail.mutedRanges(in: "a …").count == 1, "one live marker")
    expect(LiveTextTail.mutedRanges(in: "…\nc\nd …").count == 2, "truncation and live markers")
    expect(LiveTextTail.mutedRanges(in: "Слушаю…").isEmpty, "empty hint has no marker")
}

test_live_text_muted_markers()


func test_streaming_text_style_keeps_white_base() {
    let styled = StreamingTextStyle.attributed("a …")
    var firstColor: NSColor?
    styled.enumerateAttribute(
        .foregroundColor, in: NSRange(location: 0, length: styled.length), options: []
    ) { value, range, _ in
        if range.location == 0 { firstColor = value as? NSColor }
    }
    expect(firstColor?.isEqual(NSColor.white) == true, "base streaming text stays white")
}

test_streaming_text_style_keeps_white_base()


func test_streaming_text_style_keeps_overlay_font() {
    // setAttributedString сбрасывал шрифт на Helvetica 12: живой текст выглядел
    // иначе, чем строка статуса. Атрибут .font обязан задаваться стилем.
    let styled = StreamingTextStyle.attributed("a …")
    let full = NSRange(location: 0, length: styled.length)
    var fonts: [NSFont] = []
    var covered = 0
    styled.enumerateAttribute(.font, in: full, options: []) { value, range, _ in
        if let font = value as? NSFont {
            fonts.append(font)
            covered += range.length
        }
    }
    expect(covered == styled.length, "every character carries an explicit font")
    expect(fonts.allSatisfy { $0 == StreamingTextStyle.font }, "font matches overlay font")
    expect(StreamingTextStyle.font.pointSize == 14, "overlay font is 14pt")
    expect(
        StreamingTextStyle.font.fontName == NSFont.systemFont(ofSize: 14, weight: .medium).fontName,
        "overlay font is the same system font as the status label")
}

test_streaming_text_style_keeps_overlay_font()

func test_hallucination_filter_discards_short_fillers() {
    expect(HallucinationFilter.isFiller("  Okay, "), "normalized filler")
    expect(HallucinationFilter.shouldDiscard(text: "Okay.", duration: 0.54), "short okay")
    expect(HallucinationFilter.shouldDiscard(text: "Oh.", duration: 1.0), "short oh")
    expect(!HallucinationFilter.shouldDiscard(text: "Okay.", duration: 3.0), "long okay")
    expect(!HallucinationFilter.shouldDiscard(text: "Перец Кастян перец.", duration: 1.0), "real text")
}

test_hallucination_filter_discards_short_fillers()


func test_hotkey_events_are_swallowed_only_for_combo() {
    let cfg = HotkeyConfiguration(keyCode: 14, requiresCommand: true, requiresControl: true,
                                  requiresOption: false, requiresShift: false)
    expect(HotkeyEventFilter.shouldSwallow(keyCode: 14, flags: [.maskCommand, .maskControl], configuration: cfg),
           "combo key swallowed")
    expect(!HotkeyEventFilter.shouldSwallow(keyCode: 16, flags: [.maskCommand, .maskControl], configuration: cfg),
           "other key passes")
    expect(!HotkeyEventFilter.shouldSwallow(keyCode: 14, flags: [.maskCommand], configuration: cfg),
           "missing control passes")
    expect(HotkeyEventFilter.shouldSwallow(keyCode: 14, flags: [.maskCommand, .maskControl, .maskAlternate], configuration: cfg),
           "extra option still swallowed")
}

test_hotkey_events_are_swallowed_only_for_combo()


func test_hotkey_event_snapshot_prefers_event_flags() {
    let cmd: CGEventFlags = [.maskCommand]
    let down = HotkeyEventSnapshot.make(
        eventFlags: cmd, eventKeyCode: 14, type: .keyDown,
        configuredKeyCode: 14, sourceKeyHeld: false)
    expect(down.flags == cmd, "event flags used")
    expect(down.keyHeld, "keyDown of hotkey counts as held even when tap swallows it")
    let up = HotkeyEventSnapshot.make(
        eventFlags: cmd, eventKeyCode: 14, type: .keyUp,
        configuredKeyCode: 14, sourceKeyHeld: true)
    expect(!up.keyHeld, "keyUp of hotkey releases")
    let other = HotkeyEventSnapshot.make(
        eventFlags: cmd, eventKeyCode: 0, type: .keyDown,
        configuredKeyCode: 14, sourceKeyHeld: true)
    expect(other.keyHeld, "unrelated keydown preserves held state")
    let flagsChanged = HotkeyEventSnapshot.make(
        eventFlags: cmd, eventKeyCode: 14, type: .flagsChanged,
        configuredKeyCode: 14, sourceKeyHeld: true)
    expect(flagsChanged.keyHeld, "flagsChanged preserves held state")
}

test_hotkey_event_snapshot_prefers_event_flags()

func test_hotkey_cancel_key_is_escape() {
    expect(HotkeyEventFilter.isCancelKey(keyCode: 53), "escape cancels")
    expect(!HotkeyEventFilter.isCancelKey(keyCode: 14), "hotkey does not cancel")
}

test_hotkey_cancel_key_is_escape()

func test_local_server_compat_aliases_old_bridge() {
    expect(LocalServerCompat.bridgeArgument == "--stt-bridge", "compat argument")
    expect(LocalServerCompat.bridgePort == 18099, "compat port")
}

test_local_server_compat_aliases_old_bridge()

func test_instance_lock_lives_in_application_support_and_splits_roles() {
    let home = URL(fileURLWithPath: "/Users/tester")
    let gui = SingleInstancePolicy.lockPath(for: ["VoiceCapture"], homeDirectory: home)
    let bridge = SingleInstancePolicy.lockPath(
        for: ["VoiceCapture", LocalServerCompat.bridgeArgument], homeDirectory: home)
    expect(
        gui == "/Users/tester/Library/Application Support/VoiceCapture/voicecapture.lock",
        "gui lock lives in Application Support")
    expect(
        bridge ==
            "/Users/tester/Library/Application Support/VoiceCapture/voicecapture-bridge.lock",
        "bridge lock lives in Application Support")
    expect(gui != bridge, "roles use different lock files, bridge can run beside the app")
    expect(!gui.contains("var/folders"), "lock must not live in the per-session TMPDIR")
    expect(SingleInstancePolicy.role([]) == .gui, "normal launch is the gui role")
    expect(
        SingleInstancePolicy.role(["VoiceCapture", LocalServerCompat.bridgeArgument]) == .bridge,
        "bridge argument means bridge role")
    expect(
        SingleInstancePolicy.allowsSettingsUI(arguments: ["VoiceCapture"]),
        "gui opens the settings window")
    expect(
        !SingleInstancePolicy.allowsSettingsUI(
            arguments: ["VoiceCapture", LocalServerCompat.bridgeArgument]),
        "bridge never opens settings: its hotkey monitor is nil and saving settings crashed")
}

test_instance_lock_lives_in_application_support_and_splits_roles()

run_fn_tests()

if failures.isEmpty {
    print("HOTKEY TESTS: PASS")
} else {
    failures.forEach { print("FAIL: \($0)") }
    print("HOTKEY TESTS: \(failures.count) FAILED")
    exit(1)
}
