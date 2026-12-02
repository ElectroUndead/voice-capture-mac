// Портировано из Normal-Switcher — https://github.com/maaatheeew/Normal-Switcher
// MIT License, Copyright (c) 2026 Matthew Avgul (см. THIRD_PARTY_NOTICES.md).
import Darwin
import Foundation

/// Системный индикатор языка у курсора: ключ `TSMLanguageIndicatorEnabled`
/// в общих настройках. Тип значения сохраняем (bool или число) — иначе
/// система может проигнорировать нашу запись.
final class GlobalIndicatorSettings: IndicatorSettingsAccess {
    private static let key = "TSMLanguageIndicatorEnabled" as CFString
    private static let domain = kCFPreferencesAnyApplication as CFString

    func read() throws -> IndicatorPreference {
        guard
            let raw = CFPreferencesCopyValue(
                Self.key, Self.domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)?
                .takeRetainedValue() as? NSNumber
        else { return .absent }

        // bool в CFPreferences приезжает как NSNumber с objCType "c".
        if String(cString: raw.objCType) == "c" {
            return .boolean(raw.boolValue)
        }
        return .integer(raw.intValue)
    }

    func apply(_ value: IndicatorPreference) throws {
        switch value {
        case .absent:
            CFPreferencesSetValue(
                Self.key, nil, Self.domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        case .boolean(let flag):
            CFPreferencesSetValue(
                Self.key, NSNumber(value: flag), Self.domain, kCFPreferencesCurrentUser,
                kCFPreferencesAnyHost)
        case .integer(let number):
            CFPreferencesSetValue(
                Self.key, NSNumber(value: number), Self.domain, kCFPreferencesCurrentUser,
                kCFPreferencesAnyHost)
        }
        guard
            CFPreferencesSynchronize(
                Self.domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        else { throw IndicatorControlError.writeFailed }
    }

    /// Индикатор рисует отдельный агент — без перезапуска настройка не применится.
    func reloadAgent() throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/killall")
        process.arguments = [
            "-u", String(getuid()), "TextInputMenuAgent",
        ]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            process.waitUntilExit()
        } catch {
            throw IndicatorControlError.writeFailed
        }
        // 0 — агент был и перезапущен, 1 — его не было; оба варианта приемлемы.
        guard process.terminationStatus == 0 || process.terminationStatus == 1 else {
            throw IndicatorControlError.writeFailed
        }
    }
}
