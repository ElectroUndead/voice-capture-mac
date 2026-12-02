// Портировано из Normal-Switcher — https://github.com/maaatheeew/Normal-Switcher
// MIT License, Copyright (c) 2026 Matthew Avgul (см. THIRD_PARTY_NOTICES.md).
import Foundation

/// Значение настройки системного индикатора языка у курсора.
/// Тип сохраняем как есть: в системе встречается и bool, и число, и отсутствие ключа.
enum IndicatorPreference: Codable, Equatable {
    case absent
    case boolean(Bool)
    case integer(Int)

    var isHidden: Bool {
        switch self {
        case .boolean(false): return true
        case .integer(0): return true
        case .absent, .boolean(true), .integer: return false
        }
    }
}

enum IndicatorControlError: Error, Equatable {
    case unavailable
    case readFailed
    case writeFailed
    case recoveryFailed
}

/// Доступ к настройке индикатора языка. Протокол нужен для тестов без системы.
protocol IndicatorSettingsAccess: AnyObject {
    func read() throws -> IndicatorPreference
    func apply(_ value: IndicatorPreference) throws
    func reloadAgent() throws
}
