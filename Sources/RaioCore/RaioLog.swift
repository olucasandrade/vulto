import Foundation

#if canImport(OSLog)
import OSLog
#endif

/// Cross-platform log sink. On Apple platforms this forwards to `os.Logger`
/// with subsystem `sh.raio.app`. Linux package tests print to stderr.
public enum RaioLog: Sendable {
    public static func debug(_ message: String, category: String = "core") {
        write(message, category: category, level: "debug")
    }

    public static func info(_ message: String, category: String = "core") {
        write(message, category: category, level: "info")
    }

    public static func error(_ message: String, category: String = "core") {
        write(message, category: category, level: "error")
    }

    private static func write(_ message: String, category: String, level: String) {
        #if canImport(OSLog)
        logger(category).log(level: osLevel(level), "\(message, privacy: .public)")
        #else
        let line = "[\(level)] sh.raio.app.\(category): \(message)\n"
        FileHandle.standardError.write(Data(line.utf8))
        #endif
    }

    #if canImport(OSLog)
    private static func logger(_ category: String) -> Logger {
        Logger(subsystem: Raio.bundleIdentifier, category: category)
    }

    private static func osLevel(_ level: String) -> OSLogType {
        switch level {
        case "debug":
            return .debug
        case "error":
            return .error
        default:
            return .info
        }
    }
    #endif
}
