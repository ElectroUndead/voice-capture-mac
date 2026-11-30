import CoreGraphics

/// Строит снимок состояния хоткея из самого CGEvent: флаги и клавишу нельзя
/// читать только из CGEventSource, если тап поглощает событие до обработки.
enum HotkeyEventSnapshot {
    static func make(
        eventFlags: CGEventFlags,
        eventKeyCode: Int,
        type: CGEventType,
        configuredKeyCode: Int,
        sourceKeyHeld: Bool
    ) -> HotkeySnapshot {
        let keyHeld: Bool
        if configuredKeyCode < 0 {
            keyHeld = true
        } else if type == .keyDown {
            keyHeld = eventKeyCode == configuredKeyCode || sourceKeyHeld
        } else if type == .keyUp {
            keyHeld = eventKeyCode != configuredKeyCode && sourceKeyHeld
        } else {
            keyHeld = sourceKeyHeld
        }
        return HotkeySnapshot(flags: eventFlags, keyHeld: keyHeld)
    }
}
