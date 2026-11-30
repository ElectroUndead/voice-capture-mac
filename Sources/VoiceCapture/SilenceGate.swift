import Foundation

/// Отсекает почти пустой сигнал до нормализации: normalize() усиливает шум и
/// заставляет модель «слышать» «Okay.» на тишине.
enum SilenceGate {
    static let minimumSamples = 1600
    static let minimumRawRMS: Float = 0.0002
    static let minimumRawPeak: Float = 0.0015

    static func isSilent(sampleCount: Int, rawRMS: Float, rawPeak: Float) -> Bool {
        sampleCount <= minimumSamples || rawRMS <= minimumRawRMS || rawPeak <= minimumRawPeak
    }
}
