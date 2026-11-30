import Foundation

/// Тайминги анимации живого окна. Всё выключается, если включено «Уменьшить движение».
enum StreamingMotion {
    static let appearanceDuration: TimeInterval = 0.12
    static let heightDuration: TimeInterval = 0.10
    static let pulseDuration: TimeInterval = 1.2

    static func shouldAnimate(reduceMotion: Bool) -> Bool {
        !reduceMotion
    }
}
