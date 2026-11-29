import Foundation

/// Короткая подсказка при первом запуске: три шага в одной строке статуса.
enum FirstRunHint {
    static func message(hotkey: String) -> String {
        "\(hotkey): зажмите → говорите → отпустите"
    }
}
