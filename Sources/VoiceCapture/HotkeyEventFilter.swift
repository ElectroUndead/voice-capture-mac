import CoreGraphics

/// Решает, можно ли «съесть» событие клавиши, чтобы оно не попало в текст.
struct HotkeyEventFilter {
    static func shouldSwallow(keyCode: Int, flags: CGEventFlags, configuration: HotkeyConfiguration) -> Bool {
        guard keyCode >= 0, keyCode == configuration.keyCode else { return false }
        let commandOK = !configuration.requiresCommand || flags.contains(.maskCommand)
        let controlOK = !configuration.requiresControl || flags.contains(.maskControl)
        let optionOK = !configuration.requiresOption || flags.contains(.maskAlternate)
        let shiftOK = !configuration.requiresShift || flags.contains(.maskShift)
        return commandOK && controlOK && optionOK && shiftOK
    }
}
