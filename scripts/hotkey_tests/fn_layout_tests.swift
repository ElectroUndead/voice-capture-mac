// Портированные тесты Fn-переключения (Normal-Switcher, MIT).
// Подключаются в scripts/hotkey_tests/main.swift.
import Foundation

// MARK: - FnTap

func test_fn_tap_switches_only_lone_press() {
    var tap = FnTap()
    expect(tap.up() == nil, "release without press switches nothing")

    tap.down(destination: "ru", withModifiers: false)
    expect(tap.up() == "ru", "lone Fn tap switches to captured destination")

    tap.down(destination: "ru", withModifiers: false)
    tap.down(destination: "en", withModifiers: false)
    expect(tap.up() == "ru", "duplicate down keeps the first destination")
    expect(tap.up() == nil, "duplicate release switches nothing")

    tap.down(destination: "en", withModifiers: false)
    tap.usedInChord()
    expect(tap.up() == nil, "Fn + key is a chord, not a tap")

    tap.down(destination: "en", withModifiers: true)
    expect(tap.up() == nil, "modifier held before Fn makes it a chord")

    tap.down(destination: nil, withModifiers: false)
    expect(tap.up() == nil, "single layout switches nothing")

    tap.down(destination: "en", withModifiers: false)
    tap.usedInChord()
    _ = tap.up()
    tap.down(destination: "ru", withModifiers: false)
    expect(tap.up() == "ru", "tap still works after a chord")

    tap.down(destination: "ru", withModifiers: false)
    tap.cancel()
    expect(tap.up() == nil, "cancel forgets the press")
}

func test_fn_tap_survives_rapid_presses() {
    var tap = FnTap()
    var switched = 0
    for index in 0..<1000 {
        let destination = index % 2 == 0 ? "ru" : "en"
        tap.down(destination: destination, withModifiers: false)
        if tap.up() != nil { switched += 1 }
    }
    expect(switched == 1000, "1000 sequential taps all switch")
}

// MARK: - Snapshot

func test_fn_snapshot_validates_actions() {
    expect(FnSettingsSnapshot(storedAction: nil, effectiveAction: 0).isValid, "nil stored is valid")
    expect(FnSettingsSnapshot(storedAction: 3, effectiveAction: 3).isValid, "3 is valid")
    expect(!FnSettingsSnapshot(storedAction: 4, effectiveAction: 0).isValid, "4 is invalid")
    expect(!FnSettingsSnapshot(storedAction: nil, effectiveAction: -1).isValid, "negative is invalid")
}

// MARK: - Fakes

final class FakeFnAccess: FnSettingsAccess {
    var stored: Int? = 1
    var effective = 1
    var failReads = false
    var failWrites = false
    var ignoreWrites = false
    var writes = 0

    init(stored: Int? = 1, effective: Int = 1) {
        self.stored = stored
        self.effective = effective
    }

    func read() throws -> FnSettingsSnapshot {
        if failReads { throw FnControlError.readFailed }
        return FnSettingsSnapshot(storedAction: stored, effectiveAction: effective)
    }

    func apply(_ snapshot: FnSettingsSnapshot) throws {
        if failWrites { throw FnControlError.writeFailed }
        writes += 1
        if ignoreWrites { return }
        stored = snapshot.effectiveAction
        effective = snapshot.effectiveAction
    }
}

func tempDefaults(_ label: String) -> UserDefaults {
    UserDefaults(suiteName: "VoiceCapture.FnTests.\(label).\(UUID().uuidString)")!
}

// MARK: - SystemFnAction

func test_fn_action_takes_over_and_restores() {
    for original in [0, 1, 2, 3] {
        let access = FakeFnAccess(stored: original, effective: original)
        let defaults = tempDefaults("takeover")
        let action = SystemFnAction(access: access, defaults: defaults)

        expect(!action.hasPendingRecovery, "fresh action has nothing to recover")
        try? action.takeOver()
        expect(access.effective == 0, "takeover sets Fn to do nothing (was \(original))")
        expect(access.writes == 1, "takeover writes exactly once")

        try? action.takeOver()
        expect(access.writes == 1, "second takeover writes nothing")

        try? action.restore()
        expect(access.effective == original, "restore returns the original action \(original)")
        expect(!action.hasPendingRecovery, "restore clears the recovery record")

        let writesAfterRestore = access.writes
        try? action.restore()
        expect(access.writes == writesAfterRestore, "restore on a free action writes nothing")
    }
}

func test_fn_action_handles_failures() {
    let access = FakeFnAccess(stored: 1, effective: 1)
    let defaults = tempDefaults("failures")
    let action = SystemFnAction(access: access, defaults: defaults)

    access.failReads = true
    var failed = false
    do { try action.takeOver() } catch { failed = true }
    expect(failed, "unreadable setting blocks takeover")
    expect(!action.hasPendingRecovery, "failed read leaves no recovery record")

    access.failReads = false
    access.ignoreWrites = true
    failed = false
    do { try action.takeOver() } catch { failed = true }
    expect(failed, "silently ignored write is an error")
    expect(!action.hasPendingRecovery, "ignored write is rolled back")

    access.ignoreWrites = false
    try? action.takeOver()
    expect(access.effective == 0, "takeover works after a clean retry")

    access.failWrites = true
    failed = false
    do { try action.restore() } catch { failed = true }
    expect(failed, "failed restore is reported")
    expect(action.hasPendingRecovery, "failed restore keeps the record")

    access.failWrites = false
    try? action.restore()
    expect(access.effective == 1, "restore succeeds once writing works again")
}

func test_fn_action_respects_manual_change() {
    let access = FakeFnAccess(stored: 1, effective: 1)
    let defaults = tempDefaults("manual")
    let action = SystemFnAction(access: access, defaults: defaults)

    try? action.takeOver()
    // Пользователь сам вернул настройку в системе — это уже не наша запись.
    access.stored = 2
    access.effective = 2
    try? action.restore()
    expect(access.effective == 2, "manual change during the session wins")
    expect(!action.hasPendingRecovery, "manual change clears the record")
}

func test_fn_action_recovers_after_crash() {
    let access = FakeFnAccess(stored: 1, effective: 1)
    let defaults = tempDefaults("crash")
    let action = SystemFnAction(access: access, defaults: defaults)

    try? action.takeOver()
    // «Падение»: в системе осталось наше значение, запись исходного тоже.
    let crashed = SystemFnAction(access: access, defaults: defaults)
    expect(crashed.hasPendingRecovery, "crash leaves a recovery record")

    try? crashed.recover()
    expect(access.effective == 1, "recovery returns the original action")
    expect(!crashed.hasPendingRecovery, "recovery clears the record")
}

func test_fn_action_rejects_corrupt_record() {
    let access = FakeFnAccess(stored: 1, effective: 1)
    let defaults = tempDefaults("corrupt")
    defaults.set(Data("not json".utf8), forKey: SystemFnAction.recoveryKey)
    let action = SystemFnAction(access: access, defaults: defaults)

    expect(action.hasPendingRecovery, "corrupt record counts as pending")
    var failed = false
    do { try action.takeOver() } catch { failed = true }
    expect(failed, "corrupt record blocks takeover")
    expect(access.writes == 0, "corrupt record writes nothing")
}

// MARK: - Language indicator

final class FakeIndicatorAccess: IndicatorSettingsAccess {
    var value: IndicatorPreference = .boolean(true)
    var writes = 0
    var reloads = 0
    var failWrites = false

    init(value: IndicatorPreference) {
        self.value = value
    }

    func read() throws -> IndicatorPreference { value }

    func apply(_ newValue: IndicatorPreference) throws {
        if failWrites { throw IndicatorControlError.writeFailed }
        writes += 1
        value = newValue
    }

    func reloadAgent() throws { reloads += 1 }
}

func test_indicator_hides_and_restores_exact_type() {
    let originals: [IndicatorPreference] = [
        .absent, .integer(1), .boolean(true), .integer(2),
    ]
    for original in originals {
        let access = FakeIndicatorAccess(value: original)
        let defaults = tempDefaults("indicator")
        let indicator = SystemLanguageIndicator(access: access, defaults: defaults)

        try? indicator.start()
        expect(access.value.isHidden, "indicator hidden for \(original)")
        expect(access.writes == 1, "indicator hidden with one write")

        try? indicator.restore()
        expect(access.value == original, "indicator restored with its exact type \(original)")
        expect(!indicator.hasPendingRecovery, "indicator record cleared")
    }
}

func test_indicator_skips_already_hidden() {
    let access = FakeIndicatorAccess(value: .boolean(false))
    let indicator = SystemLanguageIndicator(access: access, defaults: tempDefaults("hidden"))
    try? indicator.start()
    expect(access.writes == 0, "already hidden indicator is left untouched")
    expect(access.reloads == 0, "no agent reload when nothing changed")
    expect(!indicator.hasPendingRecovery, "nothing to restore")
}

func test_indicator_recovers_after_crash_and_failure() {
    let access = FakeIndicatorAccess(value: .integer(1))
    let defaults = tempDefaults("indicator-crash")
    let indicator = SystemLanguageIndicator(access: access, defaults: defaults)

    try? indicator.start()
    let crashed = SystemLanguageIndicator(access: access, defaults: defaults)
    try? crashed.recover()
    expect(access.value == .integer(1), "crash recovery restores the indicator")
    expect(!crashed.hasPendingRecovery, "crash recovery clears the record")

    let failing = FakeIndicatorAccess(value: .integer(1))
    let defaults2 = tempDefaults("indicator-fail")
    let action = SystemLanguageIndicator(access: failing, defaults: defaults2)
    try? action.start()
    failing.failWrites = true
    var failed = false
    do { try action.restore() } catch { failed = true }
    expect(failed, "failed indicator restore is reported")
    expect(action.hasPendingRecovery, "failed indicator restore keeps the record")
}

func run_fn_tests() {
    test_fn_tap_switches_only_lone_press()
    test_fn_tap_survives_rapid_presses()
    test_fn_snapshot_validates_actions()
    test_fn_action_takes_over_and_restores()
    test_fn_action_handles_failures()
    test_fn_action_respects_manual_change()
    test_fn_action_recovers_after_crash()
    test_fn_action_rejects_corrupt_record()
    test_indicator_hides_and_restores_exact_type()
    test_indicator_skips_already_hidden()
    test_indicator_recovers_after_crash_and_failure()
}
