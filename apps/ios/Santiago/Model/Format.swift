import Foundation

/// Swiss timetable formatting using `Europe/Zurich` (CET/CEST) and POSIX 24-hour digits.
nonisolated enum SwissTime {
    static let timeZone = TimeZone(identifier: "Europe/Zurich")!

    private static let lock = NSLock()
    private static let clockFormatter: DateFormatter = makeFormatter("HH:mm")
    private static let dateFormatter: DateFormatter = makeFormatter("dd.MM.yyyy")
    private static let shortDateFormatter: DateFormatter = makeFormatter("EEE dd.MM.")

    private static func makeFormatter(_ format: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = format
        return formatter
    }

    static func date(kanteSeconds: UInt32) -> Date {
        Date(timeIntervalSince1970: TimeInterval(kanteSeconds))
    }

    static func kanteSeconds(from date: Date) -> UInt32 {
        let rounded = date.timeIntervalSince1970.rounded()
        guard rounded.isFinite, rounded > 0 else { return 0 }
        return UInt32(min(rounded, Double(UInt32.max)))
    }

    /// Formats a date as `"HH:mm"` in Swiss time (`Europe/Zurich`).
    static func clock(_ date: Date) -> String {
        lock.withLock { clockFormatter.string(from: date) }
    }

    /// Formats Unix seconds as `"HH:mm"` in Swiss time, returning `""` for `0`.
    static func clock(_ seconds: UInt32) -> String {
        seconds == 0 ? "" : clock(date(kanteSeconds: seconds))
    }

    /// Formats a date as `"dd.MM.yyyy"` in Swiss time.
    static func day(_ date: Date) -> String {
        lock.withLock { dateFormatter.string(from: date) }
    }

    /// Formats a date as `"Mon 29.12."` in Swiss time.
    static func shortDay(_ date: Date) -> String {
        lock.withLock { shortDateFormatter.string(from: date) }
    }
}

/// Human-readable formatting for durations, distances, delays, countdowns, and platforms.
nonisolated enum TransitFormat {
    static func duration(seconds: Int) -> String {
        let clamped = max(0, seconds)
        if clamped < 60 {
            return "< 1 min"
        }
        let totalMinutes = (clamped + 30) / 60
        let hours = totalMinutes / 60
        let minutes = totalMinutes % 60
        if hours == 0 {
            return "\(minutes) min"
        }
        if minutes == 0 {
            return "\(hours) h"
        }
        return "\(hours) h \(minutes) min"
    }

    static func distance(meters: Int) -> String {
        let clamped = max(0, meters)
        if clamped < 1000 {
            return "\(clamped) m"
        }
        let km = Double(clamped) / 1000.0
        if km < 10.0 {
            let tenths = (km * 10.0).rounded() / 10.0
            return String(format: "%.1f km", tenths)
        }
        return "\(Int(km.rounded())) km"
    }

    /// Formats delay in seconds as `"+3'"` or `"-1'"`, or `nil` when on time (`|delay| < 30 s`).
    static func delay(seconds: Int?) -> String? {
        guard let seconds else { return nil }
        let minutes = Int((Double(seconds) / 60.0).rounded())
        return delay(minutes: minutes)
    }

    static func delay(minutes: Int?) -> String? {
        guard let minutes, minutes != 0 else { return nil }
        return minutes > 0 ? "+\(minutes)'" : "\(minutes)'"
    }

    /// Formats countdown to a departure relative to `now` using localized keys from `shared/i18n`.
    static func countdown(departure: UInt32, now: Date, i18n: I18n) -> String {
        let diffSeconds = Int(departure) - Int(SwissTime.kanteSeconds(from: now))
        let minutes = Int((Double(diffSeconds) / 60.0).rounded())
        if minutes <= -1 {
            return i18n.t("left {1} min ago", "\(abs(minutes))")
        }
        if minutes == 0 {
            return i18n.t("leaving now")
        }
        if minutes < 60 {
            return i18n.t("in {1} min", "\(minutes)")
        }
        return SwissTime.clock(departure)
    }

    /// Formats a quay label with its localized noun and optional sectors (e.g. `"Platform 7 A–C"`).
    static func platform(_ quay: QuayInfo, i18n: I18n) -> String? {
        guard !quay.label.isEmpty else { return nil }
        let noun = i18n.t(quay.noun.i18nKey)
        if let sectors = quay.sectors, !sectors.isEmpty {
            return "\(noun) \(quay.label) \(sectors)"
        }
        return "\(noun) \(quay.label)"
    }
}

/// Overflow-safe Google encoded polyline codec supporting precision 5 (`HopWay.path`) and precision 7 (standard).
nonisolated enum PolylineCodec {
    static let standardPrecision = 7
    static let hopPrecision = 5

    static func decode(_ encoded: String, precision: Int = standardPrecision) -> [GeoPoint] {
        guard !encoded.isEmpty, precision >= 0, precision <= 9 else { return [] }
        let bytes = Array(encoded.utf8)
        let scale = pow(10.0, Double(precision))
        var points: [GeoPoint] = []
        var index = 0
        var lat: Int64 = 0
        var lon: Int64 = 0

        func nextDelta() -> Int64? {
            var result: Int64 = 0
            var shift: Int64 = 0
            var chunk: Int64 = 0
            repeat {
                guard index < bytes.count else { return nil }
                let raw = Int64(bytes[index]) - 63
                guard raw >= 0 else { return nil }
                chunk = raw
                index += 1
                result |= (chunk & 0x1F) << shift
                shift += 5
                if chunk >= 0x20 && shift >= 65 {
                    return nil
                }
            } while chunk >= 0x20
            return (result & 1) != 0 ? ~(result >> 1) : (result >> 1)
        }

        while index < bytes.count {
            guard let dLat = nextDelta(), let dLon = nextDelta() else { break }
            lat &+= dLat
            lon &+= dLon
            let point = GeoPoint(lat: Double(lat) / scale, lon: Double(lon) / scale)
            if point.isValid {
                points.append(point)
            }
        }
        return points
    }

    static func encode(_ points: [GeoPoint], precision: Int = standardPrecision) -> String {
        guard !points.isEmpty, precision >= 0, precision <= 9 else { return "" }
        let scale = pow(10.0, Double(precision))
        var output = ""
        var prevLat: Int64 = 0
        var prevLon: Int64 = 0

        func writeDelta(_ delta: Int64) {
            var value = delta < 0 ? ~(delta << 1) : (delta << 1)
            while value >= 0x20 {
                let scalar = UInt8((0x20 | (value & 0x1F)) + 63)
                output.unicodeScalars.append(UnicodeScalar(scalar))
                value >>= 5
            }
            output.unicodeScalars.append(UnicodeScalar(UInt8(value + 63)))
        }

        func quantize(_ value: Double) -> Int64 {
            guard value.isFinite else { return 0 }
            return Int64(min(max((value * scale).rounded(), -1e18), 1e18))
        }

        for point in points {
            let lat = quantize(point.lat)
            let lon = quantize(point.lon)
            writeDelta(lat - prevLat)
            writeDelta(lon - prevLon)
            prevLat = lat
            prevLon = lon
        }
        return output
    }
}

/// Foreground and background RGB colors (0xRRGGBB) for a Swiss transit line badge.
nonisolated struct LineColorPair: Hashable, Sendable {
    let backgroundRGB: UInt32
    let textRGB: UInt32

    init(backgroundRGB: UInt32, textRGB: UInt32? = nil) {
        self.backgroundRGB = backgroundRGB & 0xFF_FFFF
        self.textRGB = (textRGB ?? Self.contrastTextRGB(for: backgroundRGB)) & 0xFF_FFFF
    }

    var backgroundHex: String {
        String(format: "#%06X", backgroundRGB)
    }

    var textHex: String {
        String(format: "#%06X", textRGB)
    }

    /// Computes accessible light/dark foreground text color using WCAG relative luminance.
    static func contrastTextRGB(for rgb: UInt32) -> UInt32 {
        let r = Double((rgb >> 16) & 0xFF) / 255.0
        let g = Double((rgb >> 8) & 0xFF) / 255.0
        let b = Double(rgb & 0xFF) / 255.0
        func linear(_ c: Double) -> Double {
            c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        let luminance = 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
        return luminance > 0.42 ? 0x111111 : 0xFFFFFF
    }
}

/// Parses and queries Swiss operator line colors (`engine/rust/crates/server/src/line-colors.json`).
/// Supports all three value formats in the catalog:
/// - `"RRGGBB"`
/// - `"RRGGBB TTTTTT"` (explicit text color)
/// - `"COLOUR@PLACE;PLACE|COLOUR@PLACE;PLACE"` (disambiguated by headsign)
nonisolated struct LineColors: Sendable {
    static let empty = LineColors(operators: [:])

    private struct Variant: Sendable {
        let pair: LineColorPair
        let places: [String]
    }

    private let operators: [String: [String: [Variant]]]

    private init(operators: [String: [String: [Variant]]]) {
        self.operators = operators
    }

    /// Loads line colors from raw JSON data matching `line-colors.json`.
    init(jsonData: Data) {
        guard let raw = try? JSONDecoder().decode([String: [String: String]].self, from: jsonData) else {
            self.operators = [:]
            return
        }
        var parsed: [String: [String: [Variant]]] = [:]
        parsed.reserveCapacity(raw.count)
        for (opName, lines) in raw {
            let normalizedOp = Self.normalizeKey(opName)
            var lineMap: [String: [Variant]] = [:]
            lineMap.reserveCapacity(lines.count)
            for (lineName, spec) in lines {
                let variants = Self.parseSpec(spec)
                if !variants.isEmpty {
                    lineMap[Self.normalizeLine(lineName)] = variants
                }
            }
            parsed[normalizedOp] = lineMap
        }
        self.operators = parsed
    }

    /// Loads `line-colors.json` from the app bundle when present.
    static func loadFromBundle(_ bundle: Bundle = .main) -> LineColors {
        guard let url = bundle.url(forResource: "line-colors", withExtension: "json"),
              let data = try? Data(contentsOf: url)
        else {
            return .empty
        }
        return LineColors(jsonData: data)
    }

    var operatorCount: Int {
        operators.count
    }

    /// Resolves badge colors for an operator, line name, optional headsign, and fallback mode.
    func resolve(
        operatorName: String,
        lineName: String,
        headsign: String = "",
        mode: TransitMode = .other
    ) -> LineColorPair {
        let normOp = Self.normalizeKey(operatorName)
        let normLine = Self.normalizeLine(lineName)

        if let opLines = lookupOperator(normOp) {
            if let variants = opLines[normLine], let match = selectVariant(variants, headsign: headsign) {
                return match
            }
            if let wildcard = opLines["*"], let match = wildcard.first?.pair {
                return match
            }
        }
        return LineColorPair(backgroundRGB: mode.fallbackColorRGB)
    }

    private func lookupOperator(_ normalized: String) -> [String: [Variant]]? {
        if let exact = operators[normalized] {
            return exact
        }
        guard !normalized.isEmpty else { return nil }
        for (key, value) in operators where key.contains(normalized) || normalized.contains(key) {
            return value
        }
        return nil
    }

    private func selectVariant(_ variants: [Variant], headsign: String) -> LineColorPair? {
        guard variants.count > 1 else {
            return variants.first?.pair
        }
        let needle = headsign.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !needle.isEmpty {
            for variant in variants {
                if variant.places.contains(where: { place in
                    let p = place.lowercased()
                    return needle == p || needle.contains(p) || p.contains(needle)
                }) {
                    return variant.pair
                }
            }
        }
        return variants.first?.pair
    }

    private static func parseSpec(_ spec: String) -> [Variant] {
        spec.split(separator: "|").compactMap { part in
            let segments = part.split(separator: "@", maxSplits: 1)
            guard let colorPart = segments.first else { return nil }
            guard let pair = parseColorPair(String(colorPart)) else { return nil }
            let places: [String]
            if segments.count == 2 {
                places = segments[1]
                    .split(separator: ";")
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                    .filter { !$0.isEmpty }
            } else {
                places = []
            }
            return Variant(pair: pair, places: places)
        }
    }

    private static func parseColorPair(_ raw: String) -> LineColorPair? {
        let tokens = raw.split(whereSeparator: \.isWhitespace).map(String.init)
        guard let first = tokens.first, let bg = parseHexRGB(first) else { return nil }
        let fg = tokens.count > 1 ? parseHexRGB(tokens[1]) : nil
        return LineColorPair(backgroundRGB: bg, textRGB: fg)
    }

    private static func parseHexRGB(_ raw: String) -> UInt32? {
        let cleaned = raw.hasPrefix("#") ? String(raw.dropFirst()) : raw
        guard cleaned.count == 6, let value = UInt32(cleaned, radix: 16) else { return nil }
        return value
    }

    private static func normalizeKey(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private static func normalizeLine(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: " ", with: "")
            .uppercased()
    }
}
