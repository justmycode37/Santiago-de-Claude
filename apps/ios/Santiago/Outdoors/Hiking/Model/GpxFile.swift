import Foundation

/// A hike as a GPX file, to send to a watch or another app: one track with the points kept, and their heights where they have one.
/// Each part is a segment of its own, so that the way between two of them does not count as walked.
nonisolated struct GpxFile: Sendable {
    var name: String
    var text: String

    init(_ hike: Hike) {
        let title = hike.stretch.isEmpty ? hike.name : "\(hike.name) (\(hike.stretch.replacingOccurrences(of: " – ", with: " - ")))"
        let segments = hike.parts.map { part in
            "<trkseg>\n" + part.map { p in
                let at = "<trkpt lat=\"\(Self.degrees(p.at.lat))\" lon=\"\(Self.degrees(p.at.lon))\""
                return (p.height.map { at + "><ele>\(Self.fixed($0, 1))</ele></trkpt>" } ?? at + "/>") + "\n"
            }.joined() + "</trkseg>"
        }
        text = """
        <?xml version="1.0" encoding="UTF-8"?>
        <gpx version="1.1" creator="Santiago" xmlns="http://www.topografix.com/GPX/1/1">
        <trk><name>\(Self.escaped(title))</name>
        \(segments.joined(separator: "\n"))
        </trk>
        </gpx>

        """
        name = Self.fileName(hike.name)
    }

    private static func degrees(_ v: Double) -> String {
        fixed(v, 6)
    }
    private static func fixed(_ v: Double, _ places: Int) -> String {
        String(
            format: "%.\(places)f",
            locale: Locale(identifier: "en_US_POSIX"),
            v
        )
    }

    static func escaped(_ s: String) -> String {
        // (control characters have no place in XML, not even escaped)
        String(String
            .UnicodeScalarView(s.unicodeScalars.filter { $0.value >= 32 && $0.value != 0xFFFE && $0.value != 0xFFFF }))
            .replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(
                of: ">",
                with: "&gt;"
            )
    }

    /// "Weg 3: Bern/Thun" → "Weg 3 Bern Thun.gpx"
    static func fileName(_ name: String) -> String {
        let bad = CharacterSet(charactersIn: "/\\:?*\"<>|").union(.controlCharacters).union(.newlines)
        let words = name.components(separatedBy: bad).joined(separator: " ").split(separator: " ")
            .joined(separator: " ")
        let short = String(words.drop { $0 == "." }.prefix(60)).trimmingCharacters(in: .whitespaces)
        return (short.isEmpty ? String(localized: "Hike") : short) + ".gpx"
    }
}
