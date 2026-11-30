import Foundation

/// Formats Codex quota values and dates in the expanded notch.
enum CodexUsageSummaryFormatter {
    static let placeholder = "—"
    private static let datePattern: Date.FormatString = "\(month: .twoDigits)/\(day: .twoDigits) \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits)"

    /// `重置卡 2 张` — count only; the app never redeems a credit. The single
    /// space before the unit is deliberate: the user reads `2张` as too tight.
    /// Unknown stays `重置卡 —`, and positive counts and zero share the unit.
    static func resetCredits(_ snapshot: CodexUsageSnapshot) -> String {
        guard let count = snapshot.resetAvailableCount, count >= 0 else {
            return "重置卡 \(placeholder)"
        }
        return "重置卡 \(count) 张"
    }

    static func percent(_ value: Double?) -> String {
        guard let value, value.isFinite else { return placeholder }
        return "\(Int(value.rounded()))%"
    }

    static func time(_ date: Date?, calendar: Calendar = .current, locale: Locale = .current) -> String {
        guard let date else { return placeholder }
        return date.formatted(Date.VerbatimFormatStyle(format: datePattern, locale: locale,
                                                       timeZone: calendar.timeZone, calendar: calendar))
    }
}
