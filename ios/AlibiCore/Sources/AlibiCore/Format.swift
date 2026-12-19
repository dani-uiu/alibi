import Foundation

/// Number formatting shared by the app and the core.
/// Coordinates always use a dot decimal so they can be copied anywhere; everything else
/// follows the user's locale.
public enum Format {
    private static let posix = Locale(identifier: "en_US_POSIX")

    public static func fixed(_ value: Double, _ decimals: Int) -> String {
        String(format: "%.\(decimals)f", locale: posix, value)
    }

    public static func coordinate(_ p: LatLng) -> String {
        "\(fixed(p.latitude, 6)), \(fixed(p.longitude, 6))"
    }

    /// "850 m", "12.4 km" (locale decimal mark).
    public static func distance(_ meters: Double, locale: Locale = .current) -> String {
        if meters < 1000 {
            return "\(Int(meters.rounded())) m"
        }
        let km = meters / 1000
        let formatter = NumberFormatter()
        formatter.locale = locale
        formatter.minimumFractionDigits = km < 100 ? 1 : 0
        formatter.maximumFractionDigits = km < 100 ? 1 : 0
        return "\(formatter.string(from: NSNumber(value: km)) ?? fixed(km, 1)) km"
    }

    /// "0:45", "12:03", "1:02:03".
    public static func clock(_ seconds: Int) -> String {
        let s = max(seconds, 0)
        let h = s / 3600
        let m = (s % 3600) / 60
        let sec = s % 60
        return h > 0
            ? String(format: "%d:%02d:%02d", locale: posix, h, m, sec)
            : String(format: "%d:%02d", locale: posix, m, sec)
    }

    /// Rough duration for summaries: "45 s", "12 min", "1 h 05 min".
    public static func duration(_ seconds: Int) -> String {
        let s = max(seconds, 0)
        if s < 60 { return "\(s) s" }
        let minutes = (s + 30) / 60
        if minutes < 60 { return "\(minutes) min" }
        return String(format: "%d h %02d min", locale: posix, minutes / 60, minutes % 60)
    }
}
