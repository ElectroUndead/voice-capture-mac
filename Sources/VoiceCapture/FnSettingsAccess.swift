// Портировано из Normal-Switcher — https://github.com/maaatheeew/Normal-Switcher
// MIT License, Copyright (c) 2026 Matthew Avgul (см. THIRD_PARTY_NOTICES.md).
import Foundation

/// Доступ к системному действию Fn / 🌐. Отдельный протокол нужен, чтобы
/// логику «занять → восстановить» можно было проверять без системы.
protocol FnSettingsAccess: AnyObject {
    func read() throws -> FnSettingsSnapshot
    func apply(_ snapshot: FnSettingsSnapshot) throws
}

enum FnControlError: Error, Equatable {
    /// На этой macOS нет нужных символов HIToolbox — Fn не трогаем.
    case unavailable
    case readFailed
    case writeFailed
    /// Восстановить исходное действие после сбоя не удалось.
    case recoveryFailed

    var message: String {
        switch self {
        case .unavailable: return "система не отдаёт настройку Fn"
        case .readFailed: return "не удалось прочитать действие Fn"
        case .writeFailed: return "не удалось изменить действие Fn"
        case .recoveryFailed: return "не удалось вернуть исходное действие Fn"
        }
    }
}
