import Foundation

enum DiagnosticReport {
    static func render(
        version: String,
        bundleID: String,
        macOS: String,
        axTrusted: Bool,
        micGranted: Bool,
        inputDevice: String,
        hotkey: String,
        monitor: String,
        backend: String,
        historyCount: Int,
        lastRecognition: String?
    ) -> String {
        [
            "VoiceCapture \(version)",
            "bundle=\(bundleID)",
            "macOS=\(macOS)",
            "ax=\(axTrusted ? "yes" : "no")",
            "mic=\(micGranted ? "yes" : "no")",
            "input=\(inputDevice)",
            "hotkey=\(hotkey)",
            "monitor=\(monitor)",
            "backend=\(backend)",
            "history=\(historyCount)",
            "last=\(lastRecognition ?? "none")",
        ].joined(separator: "\n")
    }
}
