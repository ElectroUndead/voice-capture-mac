import Foundation

/// Короткие подсказки для однострочного окна статуса: что делать дальше.
enum ErrorGuidance {
    static func message(_ raw: String) -> String {
        switch raw {
        case "Не удалось начать запись": return "Запись не началась → Диагностика"
        case "Тишина — ничего не сказано": return "Тишина → Повторите"
        case "Сначала скачайте Fluid Speech Pro в настройках": return "Нет модели → Настройки"
        case "Распознавание зависло — попробуйте снова": return "Зависло → Повторите"
        case "GigaAM: превышено время обработки": return "Таймаут → Повторите"
        case "Распознавание не дало результата", "Пустой результат": return "Пусто → Повторите"
        case "Перевод требует macOS 15+": return "Нужна macOS 15+"
        default:
            if raw.hasPrefix("Перевод: ") { return "Перевод недоступен → Диагностика" }
            if raw.hasPrefix("Не удалось удалить модель: ") { return "Не удалось удалить → Диагностика" }
            return raw
        }
    }
}