import AppKit
import CoreGraphics
import Foundation

/// Глобальный монитор горячих клавиш в стиле "hold-to-talk".
///
/// Логика: пользователь зажимает комбинацию модификаторов (по умолчанию Cmd+Ctrl),
/// опционально вместе с обычной клавишей (например E для Cmd+E).
/// Как только ВСЕ требуемые модификаторы и клавиша зажаты одновременно — onPress().
/// Как только что-то из этого отпущено — onRelease().
///
/// Дополнительные модификаторы (удерживаются вместе с основной комбинацией):
/// - ⌥ Option — перевести результат (Apple Translation);
/// - ⇧ Shift  — не вставлять, а добавить результат задачей в список дел.
///
/// Реализация: глобальный CGEventTap (flagsChanged/keyDown/keyUp). Каждое событие
/// перечитывает актуальное состояние клавиатуры через CGEventSource, поэтому
/// пропущенное событие не оставляет залипшее состояние. Если tap недоступен или
/// отключён системой, монитор восстанавливает его, а при повторных сбоях
/// переключается на опрос состояния.
final class GlobalHotkeyMonitor {
    var onPress: () -> Void = {}
    /// (shouldTranslate, asTodo) — состояние доп. модификаторов на момент отпускания.
    var onRelease: (Bool, Bool) -> Void = { _, _ in }
    /// Включает/выключает языковой бейдж в оверлее прямо во время записи.
    var onTranslationModifierChanged: (Bool) -> Void = { _ in }
    /// Включает/выключает бейдж «задача» в оверлее во время записи.
    var onTodoModifierChanged: (Bool) -> Void = { _ in }
    /// Escape: закрыть оверлей и отменить текущую запись/обработку.
    var onCancel: () -> Void = {}

    private var settings: AppSettings
    private var timer: Timer?
    private var watchdogTimer: Timer?
    private var eventTap: CFMachPort?
    private var tapSource: CFRunLoopSource?
    private var stateMachine: HotkeyStateMachine
    private let recoveryPolicy = HotkeyRecoveryPolicy()
    private var disabledEvents: [Date] = []
    private var generation = 0
    private var mode: HotkeyMonitorMode = .stopped
    private var recoveryCount = 0
    private var cancelKeyDown = false
    private var lastError: String?

    init(settings: AppSettings) {
        self.settings = settings
        self.stateMachine = HotkeyStateMachine(configuration: Self.configuration(from: settings))
    }

    private var configuration: HotkeyConfiguration { Self.configuration(from: settings) }

    var diagnosticSummary: String {
        HotkeyMonitorDiagnostics(
            mode: mode,
            tapEnabled: eventTap.map { CGEvent.tapIsEnabled(tap: $0) } ?? false,
            generation: generation,
            recoveryCount: recoveryCount,
            lastError: lastError
        ).render()
    }

    func updateSettings(_ s: AppSettings) {
        self.settings = s
        stateMachine.configuration = Self.configuration(from: s)
    }

    // MARK: - Accessibility

    @discardableResult
    static func ensureAccessibilityPermission(prompt: Bool) -> Bool {
        let opts =
            [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: prompt] as CFDictionary
        return AXIsProcessTrustedWithOptions(opts)
    }

    // MARK: - Start/Stop

    func start() {
        guard timer == nil && eventTap == nil else { return }
        if startEventTap() { return }
        mode = .polling
        startPolling()
    }

    func stop() {
        releaseActiveHold()
        generation += 1
        mode = .stopped
        tearDownTap()
        timer?.invalidate()
        timer = nil
        disabledEvents.removeAll()
        stateMachine.reset()
        // Бейджи сбрасываются безусловно: подписчики игнорируют вызовы вне записи.
        onTranslationModifierChanged(false)
        onTodoModifierChanged(false)
    }

    // MARK: - Event tap

    private static func configuration(from settings: AppSettings) -> HotkeyConfiguration {
        HotkeyConfiguration(
            keyCode: settings.hotkeyKeyCode,
            requiresCommand: settings.hotkeyRequiresCommand,
            requiresControl: settings.hotkeyRequiresControl,
            requiresOption: settings.hotkeyRequiresOption,
            requiresShift: settings.hotkeyRequiresShift)
    }

    private func startEventTap() -> Bool {
        let mask =
            (1 << CGEventType.flagsChanged.rawValue)
            | (1 << CGEventType.keyDown.rawValue)
            | (1 << CGEventType.keyUp.rawValue)
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        guard
            let tap = CGEvent.tapCreate(
                tap: .cgSessionEventTap,
                place: .headInsertEventTap,
                options: .defaultTap,
                eventsOfInterest: CGEventMask(mask),
                callback: { _, type, event, refcon in
                    guard let refcon else { return Unmanaged.passUnretained(event) }
                    let monitor = Unmanaged<GlobalHotkeyMonitor>.fromOpaque(refcon)
                        .takeUnretainedValue()
                    monitor.handleTapEvent(type: type, event: event)
                    let keyCode = Int(event.getIntegerValueField(.keyboardEventKeycode))
                    if (type == .keyDown || type == .keyUp),
                       HotkeyEventFilter.shouldSwallow(
                           keyCode: keyCode,
                           flags: event.flags,
                           configuration: monitor.configuration) {
                        return nil
                    }
                    return Unmanaged.passUnretained(event)
                },
                userInfo: refcon)
        else {
            lastError = "event tap unavailable"
            VCLog.hotkey.error("event tap unavailable, falling back to polling")
            return false
        }

        mode = .tap
        generation += 1
        stateMachine.configuration = Self.configuration(from: settings)
        stateMachine.reset()
        eventTap = tap
        if let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) {
            tapSource = source
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        }
        CGEvent.tapEnable(tap: tap, enable: true)
        disabledEvents.removeAll()
        lastError = nil
        startWatchdog()
        VCLog.hotkey.info("event tap started")
        return true
    }

    private func tearDownTap() {
        if let tap = eventTap { CGEvent.tapEnable(tap: tap, enable: false) }
        if let source = tapSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        }
        if let tap = eventTap { CFMachPortInvalidate(tap) }
        eventTap = nil
        tapSource = nil
        watchdogTimer?.invalidate()
        watchdogTimer = nil
    }

    fileprivate func handleTapEvent(type: CGEventType, event: CGEvent) {
        let eventGeneration = generation
        guard mode == .tap, eventGeneration == generation, eventTap != nil else { return }

        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            disabledEvents.append(Date())
            let enabled = tapIsEnabled()
            lastError = "event tap disabled by system"
            VCLog.hotkey.info("event tap disabled (enabled=\(enabled))")
            applyRecovery(tapEnabled: enabled, generation: eventGeneration)
            return
        }

        guard type == .flagsChanged || type == .keyDown || type == .keyUp else { return }

        let keyCode = Int(event.getIntegerValueField(.keyboardEventKeycode))
        if type == .keyDown && HotkeyEventFilter.isCancelKey(keyCode: keyCode) {
            if !cancelKeyDown {
                cancelKeyDown = true
                DispatchQueue.main.async { [weak self] in self?.onCancel() }
            }
        } else if type == .keyUp && HotkeyEventFilter.isCancelKey(keyCode: keyCode) {
            cancelKeyDown = false
        }

        // Состояние читается из CGEventSource на каждом событии: данные самой
        // очереди событий могут быть просрочены после пропущенного события.
        let sourceKeyHeld = settings.hotkeyKeyCode < 0 || CGEventSource.keyState(
            .combinedSessionState, key: CGKeyCode(settings.hotkeyKeyCode))
        let snapshot = HotkeyEventSnapshot.make(
            eventFlags: event.flags,
            eventKeyCode: keyCode,
            type: type,
            configuredKeyCode: settings.hotkeyKeyCode,
            sourceKeyHeld: sourceKeyHeld)
        DispatchQueue.main.async { [weak self] in
            self?.apply(snapshot, generation: eventGeneration)
        }
    }

    // MARK: - Polling fallback

    private func startPolling() {
        let t = Timer(timeInterval: 0.03, repeats: true) { [weak self] _ in
            self?.poll()
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
        VCLog.hotkey.info("modifier monitor started (polling)")
    }

    private func poll() {
        guard mode == .polling else { return }
        apply(freshSnapshot(), generation: generation)
    }

    private func freshSnapshot() -> HotkeySnapshot {
        let flags = CGEventSource.flagsState(.combinedSessionState)
        let keyCode = settings.hotkeyKeyCode
        let keyHeld = keyCode < 0
            ? true
            : CGEventSource.keyState(.combinedSessionState, key: CGKeyCode(keyCode))
        return HotkeySnapshot(flags: flags, keyHeld: keyHeld)
    }

    // MARK: - Watchdog / recovery

    private func startWatchdog() {
        let t = Timer(timeInterval: 10, repeats: true) { [weak self] _ in
            self?.runWatchdog()
        }
        RunLoop.main.add(t, forMode: .common)
        watchdogTimer = t
    }

    private func runWatchdog() {
        guard mode == .tap else { return }
        let cutoff = Date().addingTimeInterval(-recoveryPolicy.disabledWindow)
        disabledEvents = disabledEvents.filter { $0 > cutoff }
        applyRecovery(tapEnabled: tapIsEnabled(), generation: generation)
    }

    private func tapIsEnabled() -> Bool {
        guard let tap = eventTap else { return false }
        return CGEvent.tapIsEnabled(tap: tap)
    }

    private func applyRecovery(tapEnabled: Bool, generation: Int) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.generation == generation, self.mode == .tap else { return }
            let action = self.recoveryPolicy.action(
                tapEnabled: tapEnabled,
                disabledEvents: self.disabledEvents,
                now: Date())
            switch action {
            case .none:
                break
            case .reenable:
                if let tap = self.eventTap { CGEvent.tapEnable(tap: tap, enable: true) }
                if self.tapIsEnabled() {
                    self.lastError = nil
                    VCLog.hotkey.info("event tap re-enabled")
                    self.apply(self.freshSnapshot(), generation: generation)
                } else {
                    VCLog.hotkey.error("event tap remained disabled after re-enable; recreating")
                    self.recreateTapOrFallback(failureReason: "event tap re-enable failed")
                }
            case .recreate:
                self.recreateTapOrFallback(failureReason: "event tap recreate failed")
            case .fallbackToPolling:
                self.releaseActiveHold()
                self.tearDownTap()
                self.fallbackToPolling(reason: "event tap fallback requested")
            }
        }
    }

    private func recreateTapOrFallback(failureReason: String) {
        releaseActiveHold()
        tearDownTap()
        if startEventTap() { return }
        fallbackToPolling(reason: failureReason)
    }

    private func releaseActiveHold() {
        apply(HotkeySnapshot(flags: [], keyHeld: false), generation: generation)
    }

    private func fallbackToPolling(reason: String) {
        releaseActiveHold()
        stateMachine.reset()
        recoveryCount += 1
        mode = .polling
        startPolling()
        lastError = reason
        VCLog.hotkey.error("\(reason), falling back to polling")
    }

    // MARK: - State machine

    private func apply(_ snapshot: HotkeySnapshot, generation: Int) {
        guard self.generation == generation else { return }
        for transition in stateMachine.reduce(snapshot) {
            switch transition {
            case .press(let translationModifier, let todoModifier):
                onPress()
                onTranslationModifierChanged(translationModifier)
                onTodoModifierChanged(todoModifier)
            case .release(let shouldTranslate, let asTodo):
                // Бейджи сбрасываются до onRelease: подписчик проверяет isRecording,
                // который onRelease уже успел бы выключить.
                onTranslationModifierChanged(false)
                onTodoModifierChanged(false)
                onRelease(shouldTranslate, asTodo)
                return  // хвост release из state machine — те же сбросы бейджей
            case .translationChanged(let active):
                onTranslationModifierChanged(active)
            case .todoChanged(let active):
                onTodoModifierChanged(active)
            }
        }
    }
}
