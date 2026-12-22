import Foundation

/// Date formats used by the web app (`utils/time.js`, date-fns patterns).
public enum DateFormatting {
    /// date-fns `EEEE d LLLL` → "Tuesday 3 September"
    public static func heading(_ date: Date, locale: Locale = .current, timeZone: TimeZone = .current) -> String {
        let f = DateFormatter()
        f.locale = locale
        f.timeZone = timeZone
        f.dateFormat = "EEEE d LLLL"
        return f.string(from: date)
    }

    /// date-fns `h:mmaa 'on' d MMMM yyyy` → "3:42pm on 4 September 2024"
    public static func atTimeOnDate(_ date: Date, locale: Locale = .current, timeZone: TimeZone = .current) -> String {
        let f = DateFormatter()
        f.locale = locale
        f.timeZone = timeZone
        f.dateFormat = "h:mm"
        let time = f.string(from: date)
        f.dateFormat = "a"
        let ampm = f.string(from: date).lowercased().replacingOccurrences(of: ".", with: "")
        f.dateFormat = "d MMMM yyyy"
        let day = f.string(from: date)
        return "\(time)\(ampm) on \(day)"
    }

    /// date-fns `d MMM yyyy` → "26 Oct 2026" (`isoDateToShortDate`, used in the
    /// link page's meta row on phones).
    public static func shortDate(_ date: Date, locale: Locale = .current, timeZone: TimeZone = .current) -> String {
        let f = DateFormatter()
        f.locale = locale
        f.timeZone = timeZone
        f.dateFormat = "d MMM yyyy"
        return f.string(from: date).replacingOccurrences(of: ".", with: "")
    }

    /// Calendar-day key used for "group by day" (stable across locales).
    public static func dayKey(_ date: Date, calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }
}
