import Foundation

/// [MCL] Remote diagnostic logging. Uses the same AppLogger line format and
/// the Settings → Logs viewer, but writes to `logs/Remote/Remote-YYYY-MM-DD.log`
/// so it can be inspected/exported separately from the main app log.
enum MCLRemoteLog {
    static func debug(_ subsystem: String, _ message: String) {
        AppLogger.shared.remoteLog(message, category: "MCL", subsystem: subsystem, level: .debug)
    }

    static func info(_ subsystem: String, _ message: String) {
        AppLogger.shared.remoteLog(message, category: "MCL", subsystem: subsystem, level: .info)
    }

    static func warn(_ subsystem: String, _ message: String) {
        AppLogger.shared.remoteLog(message, category: "MCL", subsystem: subsystem, level: .warn)
    }

    static func error(_ subsystem: String, _ message: String) {
        AppLogger.shared.remoteLog(message, category: "MCL", subsystem: subsystem, level: .error)
    }
}
