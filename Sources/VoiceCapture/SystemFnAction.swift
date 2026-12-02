// Портировано из Normal-Switcher — https://github.com/maaatheeew/Normal-Switcher
// MIT License, Copyright (c) 2026 Matthew Avgul (см. THIRD_PARTY_NOTICES.md).
import Foundation

/// Временно ставит системному Fn / 🌐 действие «Ничего не делать» и возвращает
/// исходное действие при выключении, выходе или после падения приложения.
///
/// Исходное значение хранится в UserDefaults, пока мы его «держим»: если
/// приложение упадёт, следующий запуск увидит запись и вернёт настройку.
/// Если пользователь сам поменял действие Fn во время нашей работы, его выбор
/// главнее — мы не перезаписываем его при восстановлении.
final class SystemFnAction {
    /// Где хранится исходное действие, пока оно занято.
    static let recoveryKey = "originalFnSettings.v1"

    /// Что ставим на время работы: Fn = «Ничего не делать».
    static let takeover = FnSettingsSnapshot(storedAction: 0, effectiveAction: 0)

    /// Что лежит в хранилище исходного значения.
    enum PendingRecovery: Equatable {
        case none
        case valid(FnSettingsSnapshot)
        /// Запись есть, но прочитать её нельзя: возвращать нечего.
        case corrupt
    }

    private let access: FnSettingsAccess
    private let defaults: UserDefaults

    init(access: FnSettingsAccess, defaults: UserDefaults = .standard) {
        self.access = access
        self.defaults = defaults
    }

    /// Есть ли незавершённое восстановление (например, после падения).
    var hasPendingRecovery: Bool { pendingRecovery() != .none }

    /// Занимает Fn. Повторный вызов на уже занятом ничего не пишет.
    func takeOver() throws {
        switch pendingRecovery() {
        case .corrupt:
            // Сначала нужно понять, что возвращать: без этого не трогаем систему.
            throw FnControlError.recoveryFailed
        case .valid:
            // Уже занято нами: убеждаемся, что в системе всё ещё наш вариант.
            let current = try access.read()
            guard current.effectiveAction == Self.takeover.effectiveAction else {
                // Настройку поменяли вручную поверх нас — возвращать нечего.
                clearOriginal()
                throw FnControlError.writeFailed
            }
            return
        case .none:
            break
        }

        let original: FnSettingsSnapshot
        do {
            original = try access.read()
        } catch {
            throw FnControlError.readFailed
        }
        guard original.isValid else { throw FnControlError.readFailed }

        guard saveOriginal(original) else { throw FnControlError.writeFailed }

        do {
            try access.apply(Self.takeover)
            guard try access.read().effectiveAction == Self.takeover.effectiveAction else {
                throw FnControlError.writeFailed
            }
        } catch {
            // Не получилось — возвращаем как было и забываем запись.
            try? access.apply(original)
            clearOriginal()
            throw FnControlError.writeFailed
        }
    }

    /// Восстанавливает действие, если мы его всё ещё держим.
    /// - Parameter force: вернуть исходное даже если система сейчас не в нашем состоянии.
    func restore(force: Bool = false) throws {
        switch pendingRecovery() {
        case .none:
            return
        case .corrupt:
            throw FnControlError.recoveryFailed
        case .valid(let original):
            let current = try? access.read()
            if !force, let current, current.effectiveAction != Self.takeover.effectiveAction {
                // Пользователь сам поменял настройку — его выбор остаётся.
                clearOriginal()
                return
            }
            do {
                try access.apply(original)
                guard try access.read().effectiveAction == original.effectiveAction else {
                    throw FnControlError.recoveryFailed
                }
            } catch {
                // Запись оставляем: иначе исходное действие потеряется.
                throw FnControlError.recoveryFailed
            }
            clearOriginal()
        }
    }

    /// Восстановление после падения предыдущего запуска.
    func recover() throws {
        try restore(force: true)
    }

    // MARK: - Хранение исходного значения

    private func pendingRecovery() -> PendingRecovery {
        guard let data = defaults.data(forKey: Self.recoveryKey) else { return .none }
        guard let snapshot = try? JSONDecoder().decode(FnSettingsSnapshot.self, from: data),
            snapshot.isValid
        else {
            return .corrupt
        }
        return .valid(snapshot)
    }

    private func saveOriginal(_ snapshot: FnSettingsSnapshot) -> Bool {
        guard let data = try? JSONEncoder().encode(snapshot) else { return false }
        defaults.set(data, forKey: Self.recoveryKey)
        guard let readBack = defaults.data(forKey: Self.recoveryKey),
            let decoded = try? JSONDecoder().decode(FnSettingsSnapshot.self, from: readBack),
            decoded == snapshot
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
