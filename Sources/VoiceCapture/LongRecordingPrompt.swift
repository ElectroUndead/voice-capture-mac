import Foundation

/// Решает, нужна ли подтверждающая подсказка перед автовставкой длинной записи.
enum LongRecordingPrompt {
    static func shouldConfirm(seconds: TimeInterval, threshold: TimeInterval = 30) -> Bool {
        seconds > threshold
    }
}