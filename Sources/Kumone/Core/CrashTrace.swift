import Foundation

/// Temporary iOS 15 diagnostic: a small lock-protected ring buffer holding the
/// most recent settings-list row configurations. Dumped into the crash report
/// so a `_UISystemBackgroundView` assertion can be tied to a specific row.
public enum CrashTrace {
    private static let lock = NSLock()
    private static var entries: [String] = []
    private static let capacity = 120

    public static func record(_ message: String) {
        lock.lock()
        entries.append(message)
        if entries.count > capacity { entries.removeFirst(entries.count - capacity) }
        lock.unlock()
    }

    public static func snapshot() -> String {
        lock.lock()
        let copy = entries
        lock.unlock()
        return copy.joined(separator: "\n")
    }
}
