import Foundation

enum HotkeyRecoveryAction: Equatable {
    case none
    case reenable
    case recreate
    case fallbackToPolling
}

struct HotkeyRecoveryPolicy {
    let disabledWindow: TimeInterval
    let recreateThreshold: Int

    init(disabledWindow: TimeInterval = 60, recreateThreshold: Int = 3) {
        self.disabledWindow = disabledWindow
        self.recreateThreshold = recreateThreshold
    }

    func action(tapEnabled: Bool, disabledEvents: [Date], now: Date) -> HotkeyRecoveryAction {
        guard tapEnabled else { return .reenable }
        let recentCount = disabledEvents.filter { now.timeIntervalSince($0) <= disabledWindow }.count
        return recentCount >= recreateThreshold ? .recreate : .none
    }
}
