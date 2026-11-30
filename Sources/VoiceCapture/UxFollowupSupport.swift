import Foundation

/// Чистая логика для маленьких UX-дополнений: меню, подсказки и цикл истории.
enum HistoryCycle {
    static func nextIndex(current: Int?, count: Int) -> Int? {
        guard count > 0 else { return nil }
        guard let current else { return count - 1 }
        return current <= 0 ? count - 1 : current - 1
    }
}

enum UsageGuide {
    static let text = """
1. зажмите хоткей и говорите.
2. отпустите — текст появится и вставится.
3. Удерживайте ⌥ для перевода, ⇧ для списка дел.
4. История и настройки — в меню слева в статус-баре.
"""
}

enum MenuModeLabel {
    static func title(base: String, targetName: String, todoEnabled: Bool) -> String {
        var result = "\(base) · ⌥ перевод → \(targetName)"
        if todoEnabled { result += " · ⇧ todo" }
        return result
    }
}

enum BusyNotice {
    static let message = "Ещё обрабатываю → Подождите"
}

enum MicrophoneMenuSupport {
    static func title(name: String, uid: String, selectedUID: String) -> String {
        let selected = selectedUID.isEmpty ? uid.isEmpty : uid == selectedUID
        return selected ? "✓ \(name)" : name
    }
}
