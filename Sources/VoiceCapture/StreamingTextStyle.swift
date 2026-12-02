import AppKit

/// Базовый шрифт и цвет живого текста, шрифт и приглушённые служебные маркеры.
///
/// Шрифт задаётся здесь, а не только у `liveTextView.font`: `setAttributedString`
/// полностью заменяет атрибуты, и без `.font` живой текст схлопывался в дефолтный
/// Helvetica 12 regular, пока строка статуса оставалась системным 14 medium.
enum StreamingTextStyle {
    static let baseColor = NSColor.white
    static let mutedAlpha: CGFloat = 0.55
    /// Единый шрифт оверлея: и строка статуса, и живой текст.
    static let font = NSFont.systemFont(ofSize: 14, weight: .medium)

    static func attributed(
        _ text: String,
        font: NSFont = StreamingTextStyle.font
    ) -> NSAttributedString {
        let result = NSMutableAttributedString(string: text)
        let fullRange = NSRange(location: 0, length: result.length)
        result.addAttribute(.font, value: font, range: fullRange)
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
