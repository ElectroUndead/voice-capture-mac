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
/// Реализация: глобальный CGEventTap (flagsChanged/keyDown/keyUp). События несут
/// виртуальные keycode, которые не зависят от раскладки, поэтому Cmd+E работает
/// и на русской, и на английской раскладке. Если tap недоступен (нет разрешения
/// Accessibility), используется прежний опрос состояния.
final class GlobalHotkeyMonitor {
    var onPress: () -> Void = {}
    /// (shouldTranslate, asTodo) — состояние доп. модификаторов на момент отпускания.
    var onRelease: (Bool, Bool) -> Void = { _, _ in }
    /// Включает/выключает языковой бейдж в оверлее прямо во время записи.
    var onTranslationModifierChanged: (Bool) -> Void = { _ in }
    /// Включает/выключает бейдж «задача» в оверлее во время записи.
    var onTodoModifierChanged: (Bool) -> Void = { _ in }

    private var settings: AppSettings
    private var timer: Timer?
    private var eventTap: CFMachPort?
    private var tapSource: CFRunLoopSource?
    private var pressedKeyCodes: Set<Int> = []
    private var currentFlags: CGEventFlags = []
    private var isActive = false  // основная комбинация сейчас "нажата"
    private var translationModifierActive = false
    private var todoModifierActive = false

    init(settings: AppSettings) {
        self.settings = settings
    }

    func updateSettings(_ s: AppSettings) {
        self.settings = s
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
        startPolling()
    }

    func stop() {
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
            if let source = tapSource {
                CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            }
            eventTap = nil
            tapSource = nil
        }
        timer?.invalidate()
        timer = nil
        pressedKeyCodes.removeAll()
        currentFlags = []
        isActive = false
        if translationModifierActive {
            translationModifierActive = false
            onTranslationModifierChanged(false)
        }
        if todoModifierActive {
            todoModifierActive = false
            onTodoModifierChanged(false)
        }
    }

    // MARK: - Event tap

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
                options: .listenOnly,
                eventsOfInterest: CGEventMask(mask),
                callback: { _, type, event, refcon in
                    guard let refcon else { return Unmanaged.passUnretained(event) }
                    let monitor = Unmanaged<GlobalHotkeyMonitor>.fromOpaque(refcon)
                        .takeUnretainedValue()
                    monitor.handleTapEvent(type: type, event: event)
                    return Unmanaged.passUnretained(event)
                },
                userInfo: refcon)
        else {
            NSLog("[Hotkey] event tap недоступен, переходим на опрос")
            return false
        }

        eventTap = tap
        if let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) {
            tapSource = source
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        }
        CGEvent.tapEnable(tap: tap, enable: true)
        NSLog("[Hotkey] event tap запущен")
        return true
    }

    fileprivate func handleTapEvent(type: CGEventType, event: CGEvent) {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            // Система отключила tap (например, не успели обработать) — включаем обратно.
            if let tap = eventTap { CGEvent.tapEnable(tap: tap, enable: true) }
            return
        }

        switch type {
        case .flagsChanged:
            currentFlags = event.flags
        case .keyDown:
            pressedKeyCodes.insert(Int(event.getIntegerValueField(.keyboardEventKeycode)))
        case .keyUp:
            pressedKeyCodes.remove(Int(event.getIntegerValueField(.keyboardEventKeycode)))
        default:
            return
        }

        let flags = currentFlags
        let keyCode = settings.hotkeyKeyCode
        let keyHeld = keyCode < 0 || pressedKeyCodes.contains(keyCode)
        DispatchQueue.main.async { [weak self] in
            self?.update(flags: flags, keyHeld: keyHeld)
        }
    }

    // MARK: - Polling fallback

    private func startPolling() {
        let t = Timer(timeInterval: 0.03, repeats: true) { [weak self] _ in
            self?.poll()
        }
        RunLoop.main.add(t, forMode: .common)
        self.timer = t
        NSLog("[Hotkey] Монитор модификаторов запущен (polling)")
    }

    private func poll() {
        let flags = CGEventSource.flagsState(.combinedSessionState)
        let keyHeld: Bool
        if settings.hotkeyKeyCode >= 0 {
            keyHeld = CGEventSource.keyState(
                .combinedSessionState, key: CGKeyCode(settings.hotkeyKeyCode))
        } else {
            keyHeld = true
        }
        update(flags: flags, keyHeld: keyHeld)
    }

    // MARK: - State machine

    private func update(flags: CGEventFlags, keyHeld: Bool) {
        let allPressed = comboSatisfied(flags, keyHeld: keyHeld)
        let optionHeld =
            !settings.hotkeyRequiresOption && flags.contains(.maskAlternate)
        let shiftHeld =
            !settings.hotkeyRequiresShift && flags.contains(.maskShift)

        if allPressed && !isActive {
            isActive = true
            translationModifierActive = optionHeld
            todoModifierActive = shiftHeld
            onPress()
            onTranslationModifierChanged(translationModifierActive)
            onTodoModifierChanged(todoModifierActive)
            return
        }

        guard isActive else { return }

        if allPressed {
            if optionHeld != translationModifierActive {
                translationModifierActive = optionHeld
                onTranslationModifierChanged(optionHeld)
            }
            if shiftHeld != todoModifierActive {
                todoModifierActive = shiftHeld
                onTodoModifierChanged(shiftHeld)
            }
            return
        }

        // Основной хоткей отпущен. Используем ПРЕДЫДУЩЕЕ состояние доп. модификаторов:
        // это позволяет отпустить все клавиши одновременно между двумя poll.
        let shouldTranslate = translationModifierActive
        let asTodo = todoModifierActive
        isActive = false
        translationModifierActive = false
        todoModifierActive = false
        onTranslationModifierChanged(false)
        onTodoModifierChanged(false)
        onRelease(shouldTranslate, asTodo)
    }

    private func comboSatisfied(_ flags: CGEventFlags, keyHeld: Bool) -> Bool {
        let requires = [
            settings.hotkeyRequiresCommand,
            settings.hotkeyRequiresControl,
            settings.hotkeyRequiresOption,
            settings.hotkeyRequiresShift,
        ]
        guard requires.contains(true) else { return false }

        if settings.hotkeyRequiresCommand && !flags.contains(.maskCommand) { return false }
        if settings.hotkeyRequiresControl && !flags.contains(.maskControl) { return false }
        if settings.hotkeyRequiresOption && !flags.contains(.maskAlternate) { return false }
        if settings.hotkeyRequiresShift && !flags.contains(.maskShift) { return false }
        // Дополнительная клавиша (например E для ⌘E) должна быть зажата вместе с модификаторами.
        if !keyHeld { return false }
        return true
    }
}
