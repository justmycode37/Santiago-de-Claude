import CoreLocation
import Foundation
import Synchronization

/// Helpers that turn the engine's messages into what the app uses (apps/web/src/kante-api.ts and apps/web/src/polyline.ts in the web
/// app). Positions in the API are degrees × 10⁷; paths are Google encoded polylines, latitude first, at precision 7
/// (a vehicle's way between two stops, `HopWay.path`, at precision 5).

nonisolated extension Kante_V1_Coord {
    init(_ c: CLLocationCoordinate2D) {
        self.init()
        latE7 = Self.e7(c.latitude)
        lonE7 = Self.e7(c.longitude)
    }

    /// Degrees as the API says them; what is further out than it can say (no place on earth is) becomes its first or last, what is no number 0.
    private static func e7(_ degrees: Double) -> Int32 {
        let v = (degrees * 1e7).rounded()
        return v.isNaN ? 0 : Int32(min(max(v, Double(Int32.min)), Double(Int32.max)))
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
                if b >= 0x20 && shift >= 65 { return nil } // 13 chunks hold any number: one that goes on is not a path
            } while b >= 0x20
            return (result & 1) != 0 ? ~(result >> 1) : (result >> 1)
        }
        while i < bytes.count {
            guard let dlat = next(), let dlon = next() else { break }
            // (wrapping: a path that is not one must not stop the app on an overflow)
            lat &+= dlat
            lon &+= dlon
            out.append(CLLocationCoordinate2D(latitude: Double(lat) / f, longitude: Double(lon) / f))
        }
        return out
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
        // (so far out only for a path that is not one; the step between two, doubled, still fits)
        func whole(_ v: Double) -> Int64 {
            v.isNaN ? 0 : Int64(min(max(v.rounded(), -1e18), 1e18))
        }
        for p in points {
            let lat = whole(p.latitude * f), lon = whole(p.longitude * f)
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
    init(kante seconds: UInt32) {
        self.init(timeIntervalSince1970: TimeInterval(seconds))
    }
    /// It as such a time; one outside what the API can say becomes its first or last.
    var kanteSeconds: UInt32 {
        let s = timeIntervalSince1970.rounded()
        return s > 0 ? UInt32(min(s, Double(UInt32.max))) : 0
    }
}

nonisolated enum SwissTime {
    static let zone = TimeZone(identifier: "Europe/Zurich")!

    /// (without a locale of its own it would write the phone's digits, and "2:05 PM" where the phone is set to 12 hours)
    private static let hm = Mutex<DateFormatter>(posix("HH:mm"))

    /// Writes and reads what is not for a reader's language: always these digits, always 24 hours.
    static func posix(_ format: String) -> sending DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = zone
        f.dateFormat = format
        return f
    }

    /// "14:05" in Swiss time.
    static func clock(_ date: Date) -> String {
        hm.withLock { $0.string(from: date) }
    }
    static func clock(_ seconds: UInt32) -> String {
        seconds == 0 ? "" : clock(Date(kante: seconds))
    }
}
