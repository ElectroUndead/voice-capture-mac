import OSLog

enum VCLog {
    static let subsystem: String = "com.ivol.voicecapture"
    static let app = Logger(subsystem: subsystem, category: "app")
    static let hotkey = Logger(subsystem: subsystem, category: "hotkey")
    static let audio = Logger(subsystem: subsystem, category: "audio")
    static let recognition = Logger(subsystem: subsystem, category: "recognition")
}
