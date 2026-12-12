import CoreGraphics

/// Решает, можно ли «съесть» событие клавиши, чтобы оно не попало в текст.
struct HotkeyEventFilter {
    /// Escape — отдельная команда «закрыть/отменить», а не часть комбинации.
    static func isCancelKey(keyCode: Int) -> Bool {
        keyCode == 53
    }

    static func shouldSwallow(keyCode: Int, flags: CGEventFlags, configuration: HotkeyConfiguration) -> Bool {
        guard keyCode >= 0, keyCode == configuration.keyCode else { return false }
        // Fn + клавиша комбинации — попытка начать запись (Fn+E): событие клавиши
        // приходит раньше, чем Cmd успеет осесть во флагах, и без глотания здесь
        // буква утечёт в текст активному приложению. Обычный набор буквы без Fn
        // не затрагивается: Fn во флагах нет.
        if flags.contains(.maskSecondaryFn) { return true }
        let commandOK = !configuration.requiresCommand || flags.contains(.maskCommand)
        let controlOK = !configuration.requiresControl || flags.contains(.maskControl)
        let optionOK = !configuration.requiresOption || flags.contains(.maskAlternate)
        let shiftOK = !configuration.requiresShift || flags.contains(.maskShift)
        return commandOK && controlOK && optionOK && shiftOK
    }
}
