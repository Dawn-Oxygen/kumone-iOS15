import Foundation

/// NSRegularExpression-based stand-ins for the Swift `Regex` APIs (iOS 16+),
/// so text parsing stays on the iOS 15 deployment target. Capture groups are
/// read as UTF-16 ranges, matching `NSString` semantics.
enum BackdeployedRegex {
    static func make(_ pattern: String) -> NSRegularExpression {
        try! NSRegularExpression(pattern: pattern)
    }

    static func matches(_ regex: NSRegularExpression, in string: String) -> [NSTextCheckingResult] {
        regex.matches(in: string, range: NSRange(string.startIndex, in: string))
    }

    static func firstMatch(_ regex: NSRegularExpression, in string: String) -> NSTextCheckingResult? {
        regex.firstMatch(in: string, range: NSRange(string.startIndex, in: string))
    }

    /// Capture group `index` as a substring, or nil when the group did not
    /// participate in the match.
    static func group(_ match: NSTextCheckingResult, _ index: Int, in string: String) -> String? {
        guard index < match.numberOfRanges else { return nil }
        let range = match.range(at: index)
        guard range.location != NSNotFound, let r = Range(range, in: string) else { return nil }
        return String(string[r])
    }

    static func group(_ match: NSTextCheckingResult, _ index: Int, in string: String) -> Double? {
        group(match, index, in: string).flatMap(Double.init)
    }

    /// The remainder of `string` after the end of `match`.
    static func suffix(after match: NSTextCheckingResult, in string: String) -> String {
        let nsString = string as NSString
        let upper = match.range.location + match.range.length
        guard upper <= nsString.length else { return "" }
        return nsString.substring(from: upper)
    }
}
