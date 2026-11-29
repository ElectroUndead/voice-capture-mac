import Foundation

/// Pure helpers for the history menu. Kept separate from AppKit so the
/// assertion harness can compile them without an app target.
enum HistoryMenuSupport {
    static func lastText(_ entries: [String]) -> String? {
        entries.first
    }
}
