import Foundation

/// Every episode time string in the app: "42 min", "2 h 14 min" (rounded up, so never "0 min"), and
/// episode ages like "Today", "3d" or "Oct 2", so one episode reads the same on every screen.
enum QueueTimeFormat {
    /// Joins the parts of a metadata line. Each part is wrapped in a Unicode isolate, so a Hebrew or
    /// Arabic show title can't reorder the numbers next to it ("7 min left" must not lose its 7).
    static func line(_ parts: [String]) -> String {
        parts.map { "\u{2068}\($0)\u{2069}" }.joined(separator: " · ")
    }

    static func duration(_ seconds: TimeInterval) -> String {
        let totalMinutes = max(1, Int((seconds / 60).rounded(.up)))
        let hours = totalMinutes / 60
        let minutes = totalMinutes % 60
        if hours == 0 { return String(localized: "\(minutes) min") }
        return minutes == 0 ? String(localized: "\(hours) h") : String(localized: "\(hours) h \(minutes) min")
    }

    static func timeLeft(_ seconds: TimeInterval) -> String {
        String(localized: "\(duration(max(0, seconds))) left")
    }

    static func age(of date: Date, now: Date = .now, calendar: Calendar = .current) -> String {
        let days = calendar.dateComponents(
            [.day],
            from: calendar.startOfDay(for: date),
            to: calendar.startOfDay(for: now)
        ).day ?? 0
        switch days {
        case ..<1:
            return String(localized: "Today")
        case 1..<7:
            return String(localized: "\(days)d")
        default:
            let sameYear = calendar.isDate(date, equalTo: now, toGranularity: .year)
            return sameYear
                ? date.formatted(.dateTime.month(.abbreviated).day())
                : date.formatted(.dateTime.month(.abbreviated).day().year())
        }
    }
}
