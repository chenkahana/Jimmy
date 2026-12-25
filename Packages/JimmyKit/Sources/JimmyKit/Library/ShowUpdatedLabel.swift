import Foundation

/// The "Updated 5h ago" line under a show in the Library. It tells the age of the show's latest
/// episode (not when Jimmy last refreshed), so it stays true. Nil when the date is unknown.
public nonisolated enum ShowUpdatedLabel {
    public static func text(
        for date: Date?,
        now: Date = Date(),
        locale: Locale = .current,
        calendar: Calendar = .current
    ) -> String? {
        guard let date else { return nil }
        let age = now.timeIntervalSince(date)
        // A date in the future (clock skew, scheduled feed) reads as "just now".
        if age < 3600 {
            return String(localized: "Updated just now", bundle: .module)
        }
        if age < 7 * 86_400 {
            let formatter = RelativeDateTimeFormatter()
            formatter.locale = locale
            formatter.calendar = calendar
            formatter.unitsStyle = .abbreviated
            let relative = formatter.localizedString(for: date, relativeTo: now)
            return String(localized: "Updated \(relative)", bundle: .module)
        }
        var style = Date.FormatStyle(date: .abbreviated, time: .omitted, locale: locale, calendar: calendar)
        if calendar.isDate(date, equalTo: now, toGranularity: .year) {
            style = Date.FormatStyle(locale: locale, calendar: calendar).month(.abbreviated).day()
        }
        return String(
            localized: "updatedOnDate", defaultValue: "Updated \(date.formatted(style))", bundle: .module,
            comment: "The date of a show's latest episode, more than a week ago"
        )
    }

    /// "9+" past nine so the pill never grows wide.
    public static func badgeText(count: Int) -> String? {
        guard count > 0 else { return nil }
        return count > 9 ? "9+" : "\(count)"
    }
}
