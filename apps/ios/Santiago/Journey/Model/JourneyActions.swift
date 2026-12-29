import CoreLocation
import Foundation

// The ticket link of a journey (`ticketLink` of apps/web/src/app/journey-actions.ts).

nonisolated enum TicketLink {
    /// SBB's page to buy this journey's ticket, in SBB's own link format (read from sbb.ch), from the first stop you board to the last one you leave,
    /// at the first departure (Swiss time).
    /// Of a single ride SBB's offer for its first connection, which is this one:
    ///   /en/offer?stops=Name_I<stop id>~Name_I<stop id>&day=YYYY-MM-DD&time=HH_mm&moment=dep&trip=0_0
    /// With changes SBB's connections by the same way, to choose from:
    ///   /en?stops=Name_I<stop id>~<each change of trains>~Name_I<stop id>&day=…&time=…&moment=dep&via=true
    /// SBB's first connection may leave in the same minute and go another way: from Oberdiessbach to Zug by Luzern for CHF 41, not by Zürich
    /// for 74, and a ticket counts only on its own way.
    /// nil where there is nothing to buy: a walk only, or a stop without an id.
    static func url(for journey: Journey) -> URL? {
        let rides = journey.rides
        guard let a = rides.first?.from, let b = rides.last?.to else { return nil }
        // (the timetable's time: the ticket is for the service as timetabled, however late it runs)
        guard let dep = a.timetabledDep ?? a.expectedDep, let from = stop(a), let to = stop(b) else { return nil }
        let (day, time) = swissParts(dep), changes = changes(rides)
        var query = [
            ("stops", ([from] + changes + [to]).joined(separator: "~")),
            ("day", day),
            ("time", time),
            ("moment", "dep")
        ]
        if rides.count == 1 { query.append(("trip", "0_0")) } else if !changes.isEmpty { query.append(("via", "true")) }
        return URL(
            string: "https://www.sbb.ch/en\(rides.count == 1 ? "/offer" : "")?\(query.map { "\(formEncode($0.0))=\(formEncode($0.1))" }.joined(separator: "&"))"
        )
    }

    /// Where the journey changes from train to train, the first five: that tells one way, and its price, from another. Buses and trams do not.
    private static func changes(_ rides: [JourneyRide]) -> [String] {
        rides.filter { $0.mode == .rail }.dropLast().compactMap { stop($0.to) }.prefix(5).map(\.self)
    }

    /// "Zürich HB_I8503000"; nil without an id.
    private static func stop(_ c: Kante_V1_StopCall) -> String? {
        sbbStopID(c.uic)
            .map {
                "\(c.stopName.replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: "~", with: " "))_I\($0)"
            }
    }

    /// "2026-12-08", "14_05": the Swiss date and time of a departure.
    static func swissParts(_ seconds: UInt32) -> (day: String, time: String) {
        let d = Date(kante: seconds)
        let c = SwissTime.calendar.dateComponents([.year, .month, .day, .hour, .minute], from: d)
        return (
            String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0),
            String(format: "%02d_%02d", c.hour ?? 0, c.minute ?? 0)
        )
    }

    /// A stop's UIC number as SBB wants it: seven digits (a leading 0 is dropped).
    static func sbbStopID(_ id: String) -> String? {
        let digits = id.hasPrefix("0") ? String(id.dropFirst()) : id
        return digits.count == 7 && digits.allSatisfy(\.isNumber) ? digits : nil
    }

    /// application/x-www-form-urlencoded, as URLSearchParams writes it: letters, digits and `*-._` stay, a space is
    /// "+", everything else is percent-encoded as UTF-8.
    static func formEncode(_ s: String) -> String {
        var out = ""
        for byte in s.utf8 {
            switch byte {
            case UInt8(ascii: "a") ... UInt8(ascii: "z"), UInt8(ascii: "A") ... UInt8(ascii: "Z"),
                 UInt8(ascii: "0") ... UInt8(ascii: "9"),
                 UInt8(ascii: "*"), UInt8(ascii: "-"), UInt8(ascii: "."), UInt8(ascii: "_"):
                out.append(Character(UnicodeScalar(byte)))
            case UInt8(ascii: " "): out.append("+")
            default: out += String(format: "%%%02X", byte)
            }
        }
        return out
    }
}
