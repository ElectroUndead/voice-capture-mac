// Портировано из Normal-Switcher — https://github.com/maaatheeew/Normal-Switcher
// MIT License, Copyright (c) 2026 Matthew Avgul (см. THIRD_PARTY_NOTICES.md).
import Foundation

/// Состояние системного действия клавиши Fn / 🌐 (настройка «Действие клавиши 🌐»).
/// `storedAction` — то, что записано в системе (может отсутствовать),
/// `effectiveAction` — что реально действует сейчас. Допустимые значения 0…3.
struct FnSettingsSnapshot: Codable, Equatable {
    let storedAction: Int?
    let effectiveAction: Int

    var isValid: Bool {
        (0...3).contains(effectiveAction)
            && (storedAction.map { (0...3).contains($0) } ?? true)
    }
}
