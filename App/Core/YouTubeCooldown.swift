import Foundation

enum YouTubeCooldown {
    static func deadline(retryAfter: String?, now: Date = Date()) -> Date {
        if let retryAfter, let seconds = Double(retryAfter), seconds.isFinite, seconds >= 0 {
            return now.addingTimeInterval(max(1, seconds))
        }
        if let retryAfter {
            let format = DateFormatter()
            format.locale = Locale(identifier: "en_US_POSIX")
            format.timeZone = TimeZone(secondsFromGMT: 0)
            format.dateFormat = "EEE, dd MMM yyyy HH:mm:ss z"
            if let date = format.date(from: retryAfter), date > now { return date }
        }
        return now.addingTimeInterval(15 * 60)
    }
}
