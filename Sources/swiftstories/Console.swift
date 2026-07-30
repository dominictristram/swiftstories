import Darwin
import Foundation

/// Writes user-facing diagnostics to the appropriate output stream.
enum Console {
    private static let lock = NSLock()
    private static var reportedError = false

    /// Indicates whether an error has been reported during this run.
    static var hasReportedError: Bool {
        lock.withLock { reportedError }
    }

    /// Writes an informational message to standard output.
    /// - Parameter message: Message text to write.
    static func info(_ message: String) {
        write(message, color: nil, to: .standardOutput)
    }

    /// Writes a warning to standard error.
    /// - Parameter message: Warning text to write.
    static func warning(_ message: String) {
        write(message, color: "\u{001B}[33m", to: .standardError)
    }

    /// Writes an error to standard error and marks the run as unsuccessful.
    /// - Parameter message: Error text to write.
    static func error(_ message: String) {
        lock.withLock {
            reportedError = true
        }
        write(message, color: "\u{001B}[31m", to: .standardError)
    }

    /// Writes a success message to standard output.
    /// - Parameter message: Success text to write.
    static func success(_ message: String) {
        write(message, color: "\u{001B}[32m", to: .standardOutput)
    }

    private static func write(_ message: String, color: String?, to handle: FileHandle) {
        let descriptor = handle.fileDescriptor
        let isTerminal = isatty(descriptor) != 0
        let timestamp = isTerminal ? "" : "\(ISO8601DateFormatter().string(from: Date())) "
        let normalizedMessage = isTerminal
            ? message
            : String(message.drop(while: \.isNewline))
        let rendered: String
        if isTerminal, let color {
            rendered = "\(color)\(normalizedMessage)\u{001B}[0m"
        } else {
            rendered = timestamp + normalizedMessage
        }
        handle.write(Data((rendered + "\n").utf8))
    }
}
