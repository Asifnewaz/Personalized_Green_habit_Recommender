import Foundation

/// The API counts days, weeks and hours in Europe/Berlin, whatever the phone's time zone is.
enum BerlinDate {
    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Berlin") ?? .current
        return calendar
    }()

    /// e.g. "2026-11-24".
    static func dayString(_ date: Date) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    /// Monday = 0 … Sunday = 6.
    static func weekdayIndex(_ date: Date) -> Int {
        (calendar.component(.weekday, from: date) + 5) % 7
    }

    static func tomorrow(after date: Date) -> Date {
        calendar.date(byAdding: .day, value: 1, to: date) ?? date.addingTimeInterval(86_400)
    }

    /// Localized month name for "2026-11", e.g. "November".
    static func monthName(_ month: String, locale: Locale = .current) -> String {
        guard let number = month.split(separator: "-").last.flatMap({ Int($0) }), (1...12).contains(number) else { return month }
        var calendar = Self.calendar
        calendar.locale = locale
        return calendar.standaloneMonthSymbols[number - 1]
    }
}
