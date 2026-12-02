// Портировано из Normal-Switcher — https://github.com/maaatheeew/Normal-Switcher
// MIT License, Copyright (c) 2026 Matthew Avgul (см. THIRD_PARTY_NOTICES.md).
import Carbon
import Darwin
import Foundation

/// Системное действие Fn / 🌐 через HIToolbox.
///
/// Настройка живёт в `com.apple.HIToolbox` (`AppleFnUsageType`), а применяется
/// приватными символами `TISGetFnUsageType` / `TISUpdateFnUsageType`. Если
/// символов нет (старая macOS), доступ честно сообщает `.unavailable` —
/// приложение при этом не падает, а функцию просто нельзя включить.
final class HIToolboxSettings: FnSettingsAccess {
    private static let prefsKey = "AppleFnUsageType" as CFString
    private static let domain = "com.apple.HIToolbox" as CFString

    private static let toolboxPath =
        "/System/Library/Frameworks/Carbon.framework/Frameworks/HIToolbox.framework/HIToolbox"

    /// Один процесс-хендл на всё приложение.
    private static let handle: UnsafeMutableRawPointer? = dlopen(toolboxPath, RTLD_LAZY)

    private lazy var getFnUsage: (@convention(c) () -> Int32)? = {
        guard let handle = Self.handle, let symbol = dlsym(handle, "TISGetFnUsageType") else {
            return nil
        }
        return unsafeBitCast(symbol, to: (@convention(c) () -> Int32).self)
    }()

    private lazy var setFnUsage: (@convention(c) (Int32) -> Void)? = {
        guard let handle = Self.handle, let symbol = dlsym(handle, "TISUpdateFnUsageType") else {
            return nil
        }
        return unsafeBitCast(symbol, to: (@convention(c) (Int32) -> Void).self)
    }()

    var isAvailable: Bool { getFnUsage != nil && setFnUsage != nil }

    func read() throws -> FnSettingsSnapshot {
        guard let getFnUsage else { throw FnControlError.unavailable }
        let stored = CFPreferencesCopyValue(
            Self.prefsKey, Self.domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)?
            .takeRetainedValue() as? NSNumber
        let effective = Int(getFnUsage())
        guard (0...3).contains(effective) else { throw FnControlError.readFailed }
        return FnSettingsSnapshot(storedAction: stored?.intValue, effectiveAction: effective)
    }

    func apply(_ snapshot: FnSettingsSnapshot) throws {
        guard let setFnUsage else { throw FnControlError.unavailable }
        guard snapshot.isValid else { throw FnControlError.writeFailed }

        CFPreferencesSetValue(
            Self.prefsKey, NSNumber(value: snapshot.effectiveAction), Self.domain,
            kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        guard CFPreferencesSynchronize(
            Self.domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        else { throw FnControlError.writeFailed }

        setFnUsage(Int32(snapshot.effectiveAction))
    }
}
