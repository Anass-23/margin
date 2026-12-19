import OSLog

/// Centralized structured logging for Margin (`local.margin.notebook`).
///
/// - Important: **Privacy Rule** — Never interpolate user note text, prompts, file contents,
///   or transcript content into log messages. Only log counts, durations, byte sizes,
///   sample rates, non-sensitive device names/UIDs, and `OSStatus` / HTTP status codes.
enum AppLog: Sendable {
    static let subsystem = "local.margin.notebook"

    static let audio = Logger(subsystem: subsystem, category: "audio")
    static let whisper = Logger(subsystem: subsystem, category: "whisper")
    static let ollama = Logger(subsystem: subsystem, category: "ollama")
    static let storage = Logger(subsystem: subsystem, category: "storage")
    static let lifecycle = Logger(subsystem: subsystem, category: "lifecycle")
}
