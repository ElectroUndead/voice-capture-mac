import AppKit

/// Базовый цвет живого текста и приглушённых служебных маркеров.
enum StreamingTextStyle {
    static let baseColor = NSColor.white
    static let mutedAlpha: CGFloat = 0.55

    static func attributed(_ text: String) -> NSAttributedString {
        let result = NSMutableAttributedString(string: text)
        let fullRange = NSRange(location: 0, length: result.length)
        result.addAttribute(.foregroundColor, value: baseColor, range: fullRange)
        let muted = baseColor.withAlphaComponent(mutedAlpha)
        for range in LiveTextTail.mutedRanges(in: text) {
            result.addAttribute(
                .foregroundColor, value: muted,
                range: NSRange(location: range.location, length: range.length))
        }
        return result
    }
}
