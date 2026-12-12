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
///
/// Run loop tap'а живёт в отдельном потоке: на главном потоке распознавание,
/// вставка текста и анимация оверлея иногда останавливают его дольше таймаута
/// tap'а. Тогда система присылает `.tapDisabledByTimeout`, tap на время
/// выключается, и зажатая хоткей-клавиша утекает в активное окно. Собственный
/// поток убирает саму причину, а повторное включение делается прямо в обработчике.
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
    private var tapThread: Thread?
    private var stateMachine: HotkeyStateMachine
    private let recoveryPolicy = HotkeyRecoveryPolicy()
    private var mode: HotkeyMonitorMode = .stopped
    private var recoveryCount = 0
    private var cancelKeyDown = false

    /// Разделяемое состояние: главный поток и поток event tap'а.
    /// Все поля ниже — только под `stateLock`.
    private let stateLock = NSLock()
    private var eventTap: CFMachPort?
    private var tapSource: CFRunLoopSource?
    private var tapRunLoop: CFRunLoop?
    private var tapLive = false
    private var tapStopRequested = false
    private var generation = 0
    private var disabledEvents: [Date] = []
    private var swallowConfiguration: HotkeyConfiguration
    private var monitorKeyCode: Int
    private var lastErrorMessage: String?

    init(settings: AppSettings) {
        self.settings = settings
        self.stateMachine = HotkeyStateMachine(configuration: Self.configuration(from: settings))
        self.swallowConfiguration = Self.configuration(from: settings)
        self.monitorKeyCode = settings.hotkeyKeyCode
    }

    private var configuration: HotkeyConfiguration { Self.configuration(from: settings) }

    var diagnosticSummary: String {
        let snapshot = tapState()
        return HotkeyMonitorDiagnostics(
            mode: mode,
            tapEnabled: snapshot.port.map { CGEvent.tapIsEnabled(tap: $0) } ?? false,
            generation: snapshot.generation,
            recoveryCount: recoveryCount,
            lastError: snapshot.lastError
        ).render()
    }

    func updateSettings(_ s: AppSettings) {
        self.settings = s
        stateMachine.configuration = Self.configuration(from: s)
        stateLock.lock()
        swallowConfiguration = Self.configuration(from: s)
        monitorKeyCode = s.hotkeyKeyCode
        stateLock.unlock()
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
        guard timer == nil, tapState().port == nil else { return }
        if startEventTap() { return }
        mode = .polling
        startPolling()
    }

    func stop() {
        releaseActiveHold()
        bumpGeneration()
        mode = .stopped
        tearDownTap()
        timer?.invalidate()
        timer = nil
        clearDisabledEvents()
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
                    return monitor.handleTapCallback(type: type, event: event)
                },
                userInfo: refcon)
        else {
            setLastError("event tap unavailable")
            VCLog.hotkey.error("event tap unavailable, falling back to polling")
            return false
        }

        guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else {
            CFMachPortInvalidate(tap)
            setLastError("event tap source unavailable")
            VCLog.hotkey.error("event tap source unavailable, falling back to polling")
            return false
        }

        // До старта своего потока tap выключен, чтобы события не копились в порту.
        CGEvent.tapEnable(tap: tap, enable: false)

        stateMachine.configuration = Self.configuration(from: settings)
        stateMachine.reset()
        stateLock.lock()
        eventTap = tap
        tapSource = source
        tapRunLoop = nil
        tapLive = false
        generation += 1
        let tapGeneration = generation
        swallowConfiguration = Self.configuration(from: settings)
        monitorKeyCode = settings.hotkeyKeyCode
        disabledEvents.removeAll()
        lastErrorMessage = nil
        stateLock.unlock()

        let ready = DispatchSemaphore(value: 0)
        let thread = Thread { [weak self] in
            guard let self else {
                ready.signal()
                return
            }
            let runLoop = CFRunLoopGetCurrent()
            self.stateLock.lock()
            self.tapRunLoop = runLoop
            self.tapStopRequested = false
            self.stateLock.unlock()
            CFRunLoopAddSource(runLoop, source, .commonModes)
            self.stateLock.lock()
            self.tapLive = true
            self.stateLock.unlock()
            CGEvent.tapEnable(tap: tap, enable: true)
            ready.signal()
            // Остановку могли запросить между signal и запуском run loop.
            self.stateLock.lock()
            let stop = self.tapStopRequested
            self.stateLock.unlock()
            if stop {
                CFRunLoopRemoveSource(runLoop, source, .commonModes)
                return
            }
            CFRunLoopRun()
            CFRunLoopRemoveSource(runLoop, source, .commonModes)
        }
        thread.name = "com.ivol.voicecapture.hotkey-tap"
        thread.stackSize = 512 * 1024
        thread.qualityOfService = .userInteractive
        tapThread = thread
        thread.start()
        // Ждём готовности потока: это микросекунды, зато tap точно живой.
        if ready.wait(timeout: .now() + 2) == .timedOut {
            VCLog.hotkey.error("event tap thread did not start in time")
        }

        mode = .tap
        startWatchdog()
        VCLog.hotkey.info("event tap started (gen=\(tapGeneration))")
        return true
    }

    /// Обработчик callback'а: решение «съесть» событие принимается здесь,
    /// поэтому оно обязано быть быстрым и потокобезопасным.
    private func handleTapCallback(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        let state = tapState()
        guard state.live else { return Unmanaged.passUnretained(event) }

        handleTapEvent(type: type, event: event, generation: state.generation)

        if type == .keyDown || type == .keyUp {
            let keyCode = Int(event.getIntegerValueField(.keyboardEventKeycode))
            // Флаги события могут отставать от физически зажатых клавиш (rollover
            // при быстром аккорде): дополняем их свежим снимком состояния
            // модификаторов, иначе клавиша комбинации успеет уйти в текст.
            let effectiveFlags = event.flags.union(CGEventSource.flagsState(.combinedSessionState))
            if HotkeyEventFilter.shouldSwallow(
                keyCode: keyCode,
                flags: effectiveFlags,
                configuration: state.configuration)
            {
                return nil
            }
        }
        return Unmanaged.passUnretained(event)
    }

    private func tearDownTap() {
        stateLock.lock()
        tapLive = false
        tapStopRequested = true
        generation += 1
        let tap = eventTap
        let runLoop = tapRunLoop
        eventTap = nil
        tapSource = nil
        tapRunLoop = nil
        stateLock.unlock()

        if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
        if let tap { CFMachPortInvalidate(tap) }
        // CFRunLoopStop/WakeUp — единственные вызовы, безопасные из чужого потока.
        if let runLoop {
            CFRunLoopStop(runLoop)
            CFRunLoopWakeUp(runLoop)
        }
        tapThread = nil
        watchdogTimer?.invalidate()
        watchdogTimer = nil
    }

    fileprivate func handleTapEvent(type: CGEventType, event: CGEvent, generation eventGeneration: Int) {
        guard isCurrent(generation: eventGeneration) else { return }

        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            recordDisabledEvent()
            // Включаем tap сразу, на его собственном потоке: главный поток в этот
            // момент обычно занят распознаванием/вставкой, и каждый пропущенный
            // keyDown уходит в активное окно (в тексте появляется чужая команда).
            var reenabled = false
            if let tap = tapState().port {
                CGEvent.tapEnable(tap: tap, enable: true)
                reenabled = CGEvent.tapIsEnabled(tap: tap)
            }
            setLastError("event tap disabled by system")
            VCLog.hotkey.info("event tap disabled (reenabled=\(reenabled))")
            if !reenabled {
                DispatchQueue.main.async { [weak self] in
                    self?.applyRecovery(tapEnabled: false, generation: eventGeneration)
                }
            }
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
        let configuredKeyCode = tapState().keyCode
        let sourceKeyHeld = configuredKeyCode < 0 || CGEventSource.keyState(
            .combinedSessionState, key: CGKeyCode(configuredKeyCode))
        let snapshot = HotkeyEventSnapshot.make(
            eventFlags: event.flags,
            eventKeyCode: keyCode,
            type: type,
            configuredKeyCode: configuredKeyCode,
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
        apply(freshSnapshot(), generation: tapState().generation)
    }

    private func freshSnapshot() -> HotkeySnapshot {
        let flags = CGEventSource.flagsState(.combinedSessionState)
        let keyCode = tapState().keyCode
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
        pruneDisabledEvents(before: cutoff)
        applyRecovery(tapEnabled: tapIsEnabled(), generation: tapState().generation)
    }

    private func tapIsEnabled() -> Bool {
        guard let tap = tapState().port else { return false }
        return CGEvent.tapIsEnabled(tap: tap)
    }

    private func applyRecovery(tapEnabled: Bool, generation: Int) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isCurrent(generation: generation), self.mode == .tap else { return }
            let action = self.recoveryPolicy.action(
                tapEnabled: tapEnabled,
                disabledEvents: self.disabledEventSnapshot(),
                now: Date())
            switch action {
            case .none:
                break
            case .reenable:
                if let tap = self.tapState().port { CGEvent.tapEnable(tap: tap, enable: true) }
                if self.tapIsEnabled() {
                    self.setLastError(nil)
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
        apply(HotkeySnapshot(flags: [], keyHeld: false), generation: tapState().generation)
    }

    private func fallbackToPolling(reason: String) {
        releaseActiveHold()
        stateMachine.reset()
        recoveryCount += 1
        mode = .polling
        startPolling()
        setLastError(reason)
        VCLog.hotkey.error("\(reason), falling back to polling")
    }

    // MARK: - Shared tap state

    private struct TapState {
        let live: Bool
        let generation: Int
        let configuration: HotkeyConfiguration
        let keyCode: Int
        let port: CFMachPort?
        let lastError: String?
    }

    private func tapState() -> TapState {
        stateLock.lock()
        defer { stateLock.unlock() }
        return TapState(
            live: tapLive,
            generation: generation,
            configuration: swallowConfiguration,
            keyCode: monitorKeyCode,
            port: eventTap,
            lastError: lastErrorMessage)
    }

    private func isCurrent(generation: Int) -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return generation == self.generation
    }

    private func bumpGeneration() {
        stateLock.lock()
        generation += 1
        stateLock.unlock()
    }

    private func setLastError(_ message: String?) {
        stateLock.lock()
        lastErrorMessage = message
        stateLock.unlock()
    }

    private func recordDisabledEvent() {
        stateLock.lock()
        disabledEvents.append(Date())
        stateLock.unlock()
    }

    private func disabledEventSnapshot() -> [Date] {
        stateLock.lock()
        defer { stateLock.unlock() }
        return disabledEvents
    }

    private func pruneDisabledEvents(before cutoff: Date) {
        stateLock.lock()
        disabledEvents = disabledEvents.filter { $0 > cutoff }
        stateLock.unlock()
    }

    private func clearDisabledEvents() {
        stateLock.lock()
        disabledEvents.removeAll()
        stateLock.unlock()
    }

    // MARK: - State machine

    private func apply(_ snapshot: HotkeySnapshot, generation: Int) {
        guard isCurrent(generation: generation) else { return }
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
