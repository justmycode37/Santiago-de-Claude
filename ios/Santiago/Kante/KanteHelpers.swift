import CoreLocation
import Foundation

/// Helpers that turn the engine's messages into what the app uses (src/kante-api.ts and src/polyline.ts in the web
/// app). Positions in the API are degrees × 10⁷; paths are Google encoded polylines, latitude first, at precision 7
/// (a vehicle's way between two stops, `HopWay.path`, at precision 5).

nonisolated extension Kante_V1_Coord {
    init(_ c: CLLocationCoordinate2D) {
        self.init()
        latE7 = Int32((c.latitude * 1e7).rounded())
        lonE7 = Int32((c.longitude * 1e7).rounded())
    }

    var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: Double(latE7) / 1e7, longitude: Double(lonE7) / 1e7)
    }

    var isZero: Bool { latE7 == 0 && lonE7 == 0 }
}

nonisolated enum Polyline {
    /// The precision of a vehicle's way between two stops (`HopWay.path`); every other path's is 7.
    static let hopPrecision = 5

    static func decode(_ s: String, precision: Int = 7) -> [CLLocationCoordinate2D] {
        if PerfFlags.useOld {
            var out: [CLLocationCoordinate2D] = []
            let bytes = Array(s.utf8)
            var i = 0
            var lat: Int64 = 0, lon: Int64 = 0
            let f = pow(10.0, Double(precision))
            func next() -> Int64? {
                var result: Int64 = 0, shift: Int64 = 0
                var b: Int64
                repeat {
                    guard i < bytes.count else { return nil }
                    b = Int64(bytes[i]) - 63
                    i += 1
                    result |= (b & 0x1f) << shift
                    shift += 5
                    if b >= 0x20 && shift >= 65 { return nil }
                } while b >= 0x20
                return (result & 1) != 0 ? ~(result >> 1) : (result >> 1)
            }
            while i < bytes.count {
                guard let dlat = next(), let dlon = next() else { break }
                lat &+= dlat
                lon &+= dlon
                out.append(CLLocationCoordinate2D(latitude: Double(lat) / f, longitude: Double(lon) / f))
            }
            return out
        }
        guard !s.isEmpty else { return [] }
        let inv: Double = precision == 7 ? 1e-7 : precision == 5 ? 1e-5 : 1.0 / pow(10.0, Double(precision))
        var copy = s
        return copy.withUTF8 { bytes in
            let count = bytes.count
            var out: [CLLocationCoordinate2D] = []
            out.reserveCapacity(max(4, count >> 2))
            var i = 0
            var lat: Int64 = 0, lon: Int64 = 0
            while i < count {
                // Decode dlat
                var resLat: Int64 = 0, shift: Int64 = 0, b: Int64 = 0
                repeat {
                    if i >= count { return out }
                    b = Int64(bytes[i]) &- 63
                    i &+= 1
                    resLat |= (b & 0x1f) << shift
                    shift &+= 5
                    if b >= 0x20 && shift >= 65 { return out }
                } while b >= 0x20
                let dlat = (resLat & 1) != 0 ? ~(resLat >> 1) : (resLat >> 1)
                // Decode dlon
                var resLon: Int64 = 0
                shift = 0
                repeat {
                    if i >= count { return out }
                    b = Int64(bytes[i]) &- 63
                    i &+= 1
                    resLon |= (b & 0x1f) << shift
                    shift &+= 5
                    if b >= 0x20 && shift >= 65 { return out }
                } while b >= 0x20
                let dlon = (resLon & 1) != 0 ? ~(resLon >> 1) : (resLon >> 1)
                lat &+= dlat
                lon &+= dlon
                out.append(CLLocationCoordinate2D(latitude: Double(lat) * inv, longitude: Double(lon) * inv))
            }
            return out
        }
    }

    static func encode(_ points: [CLLocationCoordinate2D], precision: Int = 7) -> String {
        var out = ""
        var plat: Int64 = 0, plon: Int64 = 0
        let f = pow(10.0, Double(precision))
        func put(_ v: Int64) {
            var r = v < 0 ? ~(v << 1) : (v << 1)
            while r >= 0x20 {
                out.unicodeScalars.append(UnicodeScalar(UInt8((0x20 | (r & 0x1f)) + 63)))
                r >>= 5
            }
            out.unicodeScalars.append(UnicodeScalar(UInt8(r + 63)))
        }
        for p in points {
            let lat = Int64((p.latitude * f).rounded()), lon = Int64((p.longitude * f).rounded())
            put(lat - plat)
            put(lon - plon)
            plat = lat
            plon = lon
        }
        return out
    }
}

/// A mode as the app names it elsewhere (line colours, settings, icons).
nonisolated enum ModeWord: String, Sendable, CaseIterable {
    case rail, tram, bus, metro, boat, funicular, cableway, rack, lift, ondemand, other

    init(_ mode: Kante_V1_Mode) {
        switch mode {
        case .rail: self = .rail
        case .tram: self = .tram
        case .bus: self = .bus
        case .metro: self = .metro
        case .boat: self = .boat
        case .funicular: self = .funicular
        case .cableway: self = .cableway
        case .rack: self = .rack
        case .lift: self = .lift
        case .onDemand: self = .ondemand
        default: self = .other
        }
    }

    /// An SF Symbol for the mode.
    var symbol: String {
        switch self {
        case .rail, .rack: return "tram.fill"
        case .tram: return "tram"
        case .bus, .ondemand: return "bus.fill"
        case .metro: return "tram.tunnel.fill"
        case .boat: return "ferry.fill"
        case .funicular, .cableway: return "cablecar.fill"
        case .lift: return "arrow.up.arrow.down.square.fill"
        case .other: return "figure.walk"
        }
    }
}

nonisolated extension Date {
    /// A Unix-seconds time of the API.
    init(kante seconds: UInt32) { self.init(timeIntervalSince1970: TimeInterval(seconds)) }
    /// It as such a time; one outside what the API can say becomes its first or last.
    var kanteSeconds: UInt32 {
        let s = timeIntervalSince1970.rounded()
        return s > 0 ? UInt32(min(s, Double(UInt32.max))) : 0
    }
}

nonisolated enum SwissTime {
    static let zone = TimeZone(identifier: "Europe/Zurich")!

    static let hm: DateFormatter = {
        let f = DateFormatter()
        f.timeZone = zone
        f.dateFormat = "HH:mm"
        return f
    }()

    // MARK: Fast pure-integer Europe/Zurich civil math (EU/Swiss DST 1981–2099, thread-safe)

    @inline(__always)
    private static func isLeap(_ y: Int) -> Bool { (y % 4 == 0 && y % 100 != 0) || (y % 400 == 0) }

    @inline(__always)
    static func daysFromCivil(_ y0: Int, _ m: Int, _ d: Int) -> Int {
        let y = m <= 2 ? y0 - 1 : y0
        let era = (y >= 0 ? y : y - 399) / 400
        let yoe = y - era * 400
        let doy = (153 * (m + (m > 2 ? -3 : 9)) + 2) / 5 + d - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        return era * 146_097 + doe - 719_468
    }

    @inline(__always)
    static func civilFromDays(_ z0: Int) -> (year: Int, month: Int, day: Int) {
        let z = z0 + 719_468
        let era = (z >= 0 ? z : z - 146_096) / 146_097
        let doe = z - era * 146_097
        let yoe = (doe - doe / 1_460 + doe / 36_524 - doe / 146_096) / 365
        let y = yoe + era * 400
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
        let mp = (5 * doy + 2) / 153
        let d = doy - (153 * mp + 2) / 5 + 1
        let m = mp + (mp < 10 ? 3 : -9)
        return (y + (m <= 2 ? 1 : 0), m, d)
    }

    @inline(__always)
    private static func lastSunday(_ y: Int, _ m: Int) -> Int {
        let last = (m == 3 || m == 10) ? 31 : 30
        let dow = ((daysFromCivil(y, m, last) + 4) % 7 + 7) % 7
        return last - dow
    }

    /// Exact Europe/Zurich local seconds (UTC + 3600 CET or + 7200 CEST) for timestamps in 1981–2099.
    @inline(__always)
    static func localSeconds(utc ts: Int64) -> Int64? {
        // 1981-01-01 UTC = 347155200, 2100-01-01 UTC = 4102444800
        guard ts >= 347_155_200 && ts < 4_102_444_800 else { return nil }
        let approxDays = Int(ts / 86_400)
        let y = civilFromDays(approxDays).year
        let dstStart = Int64(daysFromCivil(y, 3, lastSunday(y, 3))) * 86_400 + 3_600
        let dstEnd = Int64(daysFromCivil(y, 10, lastSunday(y, 10))) * 86_400 + 3_600
        let offset: Int64 = (ts >= dstStart && ts < dstEnd) ? 7_200 : 3_600
        return ts + offset
    }

    /// "14:05" in Swiss time.
    static func clock(_ date: Date) -> String {
        if !PerfFlags.useOld, let local = localSeconds(utc: Int64(floor(date.timeIntervalSince1970))) {
            let sod = Int(local % 86_400)
            let h = sod / 3_600, m = (sod % 3_600) / 60
            return String(decoding: [UInt8(48 + h / 10), UInt8(48 + h % 10), 58, UInt8(48 + m / 10), UInt8(48 + m % 10)], as: UTF8.self)
        }
        return hm.string(from: date)
    }

    static func clock(_ seconds: UInt32) -> String {
        guard seconds != 0 else { return "" }
        if !PerfFlags.useOld, let local = localSeconds(utc: Int64(seconds)) {
            let sod = Int(local % 86_400)
            let h = sod / 3_600, m = (sod % 3_600) / 60
            return String(decoding: [UInt8(48 + h / 10), UInt8(48 + h % 10), 58, UInt8(48 + m / 10), UInt8(48 + m % 10)], as: UTF8.self)
        }
        return hm.string(from: Date(kante: seconds))
    }

    /// "1 h 05 min", "12 min".
    static func duration(_ seconds: Int) -> String {
        let m = Int((Double(seconds) / 60).rounded())
        if m < 60 { return "\(m) min" }
        let r = m % 60
        return "\(m / 60) h \(r < 10 ? "0" : "")\(r) min"
    }
}
