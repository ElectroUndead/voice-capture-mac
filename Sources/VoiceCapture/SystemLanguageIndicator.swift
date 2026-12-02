// Портировано из Normal-Switcher — https://github.com/maaatheeew/Normal-Switcher
// MIT License, Copyright (c) 2026 Matthew Avgul (см. THIRD_PARTY_NOTICES.md).
import Foundation

/// Скрывает системный индикатор языка у курсора, пока включено переключение по Fn,
/// и возвращает исходное значение при выключении или после падения.
final class SystemLanguageIndicator {
    static let recoveryKey = "originalLanguageIndicator.v1"
    static let hidden = IndicatorPreference.integer(0)

    /// Что лежит в хранилище исходного значения.
    enum PendingRecovery: Equatable {
        case none
        case valid(IndicatorPreference)
        case corrupt
    }

    private let access: IndicatorSettingsAccess
    private let defaults: UserDefaults

    init(access: IndicatorSettingsAccess, defaults: UserDefaults = .standard) {
        self.access = access
        self.defaults = defaults
    }

    var hasPendingRecovery: Bool { pendingRecovery() != .none }

    /// Прячет индикатор. Если он уже скрыт системой — ничего не пишет.
    func start() throws {
        switch pendingRecovery() {
        case .corrupt:
            throw IndicatorControlError.recoveryFailed
        case .valid:
            return  // уже спрятан нами
        case .none:
            break
        }

        let original: IndicatorPreference
        do {
            original = try access.read()
        } catch {
            throw IndicatorControlError.readFailed
        }
        guard !original.isHidden else {
            // Индикатор и так выключен — не трогаем настройку и нечего восстанавливать.
            return
        }
        guard saveOriginal(original) else { throw IndicatorControlError.writeFailed }

        do {
            try access.apply(Self.hidden)
            try access.reloadAgent()
        } catch {
            try? access.apply(original)
            try? access.reloadAgent()
            clearOriginal()
            throw IndicatorControlError.writeFailed
        }
    }

    func restore() throws {
        switch pendingRecovery() {
        case .none:
            return
        case .corrupt:
            throw IndicatorControlError.recoveryFailed
        case .valid(let original):
            do {
                try access.apply(original)
                try access.reloadAgent()
            } catch {
                // Запись оставляем: иначе исходное значение потеряется.
                throw IndicatorControlError.recoveryFailed
            }
            clearOriginal()
        }
    }

    /// Восстановление после падения предыдущего запуска.
    func recover() throws {
        try restore()
    }

    // MARK: - Хранение исходного значения

    private func pendingRecovery() -> PendingRecovery {
        guard let data = defaults.data(forKey: Self.recoveryKey) else { return .none }
        guard let value = try? JSONDecoder().decode(IndicatorPreference.self, from: data) else {
            return .corrupt
        }
        return .valid(value)
    }

    private func saveOriginal(_ value: IndicatorPreference) -> Bool {
        guard let data = try? JSONEncoder().encode(value) else { return false }
        defaults.set(data, forKey: Self.recoveryKey)
        guard let readBack = defaults.data(forKey: Self.recoveryKey),
            let decoded = try? JSONDecoder().decode(IndicatorPreference.self, from: readBack),
            decoded == value
        else {
            defaults.removeObject(forKey: Self.recoveryKey)
            return false
        }
        return true
    }

    private func clearOriginal() {
        defaults.removeObject(forKey: Self.recoveryKey)
    }
}
