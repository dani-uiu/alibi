import Foundation

/// Turns free text into a coordinate. Port of `CoordinateParser.kt`. Accepts:
///  - "19.4326, -99.1332" / "19.4326 -99.1332" / "19.4326;-99.1332"
///  - comma decimals: "19,4326; -99,1332" or "19,4326 -99,1332"
///  - map links: ".../@19.4326,-99.1332,15z", "...?q=19.4326,-99.1332", "geo:19.4326,-99.1332",
///    Apple Maps "...?ll=19.4326,-99.1332"
/// Returns nil when the text isn't a coordinate or is out of range.
public enum CoordinateParser {
    private static let num = #"[-+]?\d{1,3}(?:\.\d+)?"#
    private static let numComma = #"[-+]?\d{1,3}(?:,\d+)?"#

    private static let linkPattern = regex(#"(?:@|[?&](?:q|ll|query|destination|center|daddr|sll)=|geo:)\s*("# + num + #")\s*,\s*("# + num + ")")
    private static let dotPattern = regex("^(" + num + #")\s*(?:[,;]\s*|\s+)("# + num + ")$")
    private static let commaPattern = regex("^(" + numComma + #")\s*(?:;\s*|\s+)("# + numComma + ")$")

    public static func parse(_ input: String) -> LatLng? {
        let text = decode(input.trimmingCharacters(in: .whitespacesAndNewlines))
        if text.isEmpty { return nil }

        if let (a, b) = firstMatch(linkPattern, in: text, anchored: false) { return build(a, b) }
        if let (a, b) = firstMatch(dotPattern, in: text, anchored: true) { return build(a, b) }
        if let (a, b) = firstMatch(commaPattern, in: text, anchored: true) {
            return build(a.replacingOccurrences(of: ",", with: "."), b.replacingOccurrences(of: ",", with: "."))
        }
        return nil
    }

    /// Parses a single number typed by a person, accepting "," or "." as decimal mark.
    public static func parseNumber(_ input: String) -> Double? {
        Double(input.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: "."))
    }

    private static func build(_ latText: String, _ lngText: String) -> LatLng? {
        guard let lat = Double(latText), let lng = Double(lngText), Geo.isValid(lat, lng) else { return nil }
        return LatLng(lat, lng)
    }

    private static func decode(_ text: String) -> String {
        guard text.contains("%") else { return text }
        return text.removingPercentEncoding ?? text
    }

    private static func regex(_ pattern: String) -> NSRegularExpression {
        // The patterns are constants; a failure here is a programming error.
        try! NSRegularExpression(pattern: pattern)
    }

    private static func firstMatch(_ regex: NSRegularExpression, in text: String, anchored: Bool) -> (String, String)? {
        let range = NSRange(text.startIndex..., in: text)
        guard
            let m = regex.firstMatch(in: text, options: anchored ? [.anchored] : [], range: range),
            m.numberOfRanges >= 3,
            let r1 = Range(m.range(at: 1), in: text),
            let r2 = Range(m.range(at: 2), in: text)
        else { return nil }
        return (String(text[r1]), String(text[r2]))
    }
}
