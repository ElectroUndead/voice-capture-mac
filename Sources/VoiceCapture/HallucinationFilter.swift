import Foundation

/// Короткие filler-результаты («Okay.», «Oh.») — галлюцинации модели на
/// фрагменте без речи. Отсекаем только пока запись короткая.
enum HallucinationFilter {
    static let maximumFillerDuration: TimeInterval = 2.0
    private static let fillers: Set<String> = [
        "ok", "okay", "oh", "o", "hm", "hmm", "mm", "yes", "yeah",
        "da", "ага", "угу", "хм", "эм", "так",
    ]

    static func normalized(_ text: String) -> String {
        text.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    static func isFiller(_ text: String) -> Bool {
        fillers.contains(normalized(text))
    }

    static func shouldDiscard(text: String, duration: TimeInterval) -> Bool {
        isFiller(text) && duration < maximumFillerDuration
    }
}
