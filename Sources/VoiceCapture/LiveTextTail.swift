import Foundation

/// Показывает «хвост» живого текста: последние строки и маркер продолжающегося потока.
enum LiveTextTail {
    static func displayText(_ text: String, maxLines: Int = 4) -> String {
        guard !text.isEmpty else { return "Слушаю…" }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        let tail = Array(lines.suffix(max(1, maxLines)))
        var result = tail.joined(separator: "\n")
        if lines.count > maxLines { result = "…\n" + result }
        return result + " …"
    }

    /// Позиции служебных маркеров, которые показываем приглушённо.
    static func mutedRanges(in text: String) -> [(location: Int, length: Int)] {
        var result: [(location: Int, length: Int)] = []
        if text.hasPrefix("…\n") { result.append((0, 2)) }
        if text.hasSuffix(" …") { result.append((max(0, text.count - 2), 2)) }
        return result
    }
}
