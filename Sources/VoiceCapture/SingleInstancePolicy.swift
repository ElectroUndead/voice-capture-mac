import Foundation
import AppKit

/// Какой экземпляр приложения запускается: обычное приложение или headless STT-мост.
enum InstanceRole: Equatable {
    case gui
    case bridge
}

/// Правила одного экземпляра: где лежит замок и как попросить уже запущенное приложение
/// показать настройки вместо запуска второй копии.
enum SingleInstancePolicy {
    static let bridgeArgument = LocalServerCompat.bridgeArgument
    static let bridgeBundleIdentifier = "com.ivol.voicecapture.bridge"

    /// Уведомление для уже запущенного экземпляра: «второй запуск — покажи настройки».
    static let showSettingsNotification = Notification.Name(
        "com.ivol.voicecapture.show-settings")

    static func role(_ arguments: [String]) -> InstanceRole {
        if arguments.contains(bridgeArgument) {
            return .bridge
        }
        // Мост живёт в отдельном бандле со своим bundle id. По нему его узнаём
        // даже без аргумента: LaunchServices не считает GUI запущенным, и
        // `open -a VoiceCapture` нормально открывает меню и хоткей.
        if Bundle.main.bundleIdentifier == bridgeBundleIdentifier {
            return .bridge
        }
        return .gui
    }

    /// Настройки показывает только GUI. У моста нет монитора хоткея, поэтому окно
    /// настроек там не открывается ни из меню, ни по повторному запуску.
    static func allowsSettingsUI(arguments: [String]) -> Bool {
        role(arguments) == .gui
    }

    /// Замки разные: мост живёт рядом с приложением, но второй мост не нужен.
    static func lockFileName(for arguments: [String]) -> String {
        switch role(arguments) {
        case .gui: return "voicecapture.lock"
        case .bridge: return "voicecapture-bridge.lock"
        }
    }

    /// Application Support, а не NSTemporaryDirectory(): у разных способов запуска
    /// (Finder, терминал, ssh, LaunchServices) временная папка может отличаться,
    /// и два процесса брали разные файлы замка — отсюда дубли.
    static func lockDirectory(homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser)
        -> URL
    {
        homeDirectory
            .appendingPathComponent("Library/Application Support/VoiceCapture", isDirectory: true)
    }

    static func lockPath(
        for arguments: [String],
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> String {
        lockDirectory(homeDirectory: homeDirectory)
            .appendingPathComponent(lockFileName(for: arguments))
            .path
    }

    /// Сообщает работающему экземпляру, что его попросили открыть настройки.
    static func notifyRunningInstance() {
        DistributedNotificationCenter.default().postNotificationName(
            showSettingsNotification, object: nil, userInfo: nil, deliverImmediately: true)
    }

    /// Поднимает уже запущенное приложение на передний план (без запуска новой копии).
    static func activateRunningInstance() {
        let current = ProcessInfo.processInfo.processIdentifier
        let apps = NSRunningApplication.runningApplications(
            withBundleIdentifier: "com.ivol.voicecapture"
        ).filter { $0.processIdentifier != current }
        apps.first?.activate(options: [.activateAllWindows])
    }
}
