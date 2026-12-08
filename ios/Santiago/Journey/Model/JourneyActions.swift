import CoreLocation
import Foundation

// What the journey's buttons do (src/app/journey-actions.ts, src/shared-journey.ts): the ticket link and the share
// record the engine keeps.

nonisolated enum TicketLink {
    /// SBB's ticket page for this exact connection, ready to buy. SBB's own link format (read from sbb.ch):
    ///   /en/offer?stops=Name_I<stop id>~Name_I<stop id>&day=YYYY-MM-DD&time=HH_mm&moment=dep&trip=0_0
    /// From the first stop you board to the last one you leave, at the first departure (Swiss time), so SBB's first
    /// connection (trip=0_0) is this one. nil where there is nothing to buy: a walk only, or a stop without an id.
    static func url(for journey: Journey) -> URL? {
        let rides = journey.rides
        guard let a = rides.first?.from, let b = rides.last?.to else { return nil }
        // (the timetable's time: the ticket is for the service as timetabled, however late it runs)
        guard let dep = a.timetabledDep ?? a.expectedDep, let from = sbbStopID(a.uic), let to = sbbStopID(b.uic) else { return nil }
        let stop = { (c: Kante_V1_StopCall, id: String) in "\(c.stopName.replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: "~", with: " "))_I\(id)" }
        let (day, time) = swissParts(dep)
        let query = [("stops", "\(stop(a, from))~\(stop(b, to))"), ("day", day), ("time", time), ("moment", "dep"), ("trip", "0_0")]
            .map { "\(formEncode($0.0))=\(formEncode($0.1))" }.joined(separator: "&")
        return URL(string: "https://www.sbb.ch/en/offer?\(query)")
    }

    /// "2026-12-08", "14_05": the Swiss date and time of a departure.
    static func swissParts(_ seconds: UInt32) -> (day: String, time: String) {
        let d = Date(kante: seconds)
        let c = SwissTime.calendar.dateComponents([.year, .month, .day, .hour, .minute], from: d)
        return (String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0), String(format: "%02d_%02d", c.hour ?? 0, c.minute ?? 0))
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
            case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "A")...UInt8(ascii: "Z"), UInt8(ascii: "0")...UInt8(ascii: "9"),
                 UInt8(ascii: "*"), UInt8(ascii: "-"), UInt8(ascii: "."), UInt8(ascii: "_"):
                out.append(Character(UnicodeScalar(byte)))
            case UInt8(ascii: " "): out.append("+")
            default: out += String(format: "%%%02X", byte)
            }
        }
        return out
    }
}

enum ShareJourney {
    /// The record the engine keeps of a shared journey (`shareRecord`): both ends, the time, the exact rides.
    static func record(for journey: Journey, from: AppPlace, to: AppPlace, arriveBy: Bool, options: Kante_V1_PlanOptions) -> Kante_V1_SharedJourney {
        var s = Kante_V1_SharedJourney()
        s.from = end(from)
        s.to = end(to)
        s.mode = arriveBy ? .arrive : .depart
        s.at = arriveBy ? journey.arr : journey.dep
        s.rides = journey.ridesKey
        s.options = options
        let core = journey.coreKey
        if !core.isEmpty { s.core = core }
        s.description_p = description(journey)
        return s
    }

    private static func end(_ p: AppPlace) -> Kante_V1_ShareEnd {
        var e = Kante_V1_ShareEnd()
        e.title = p.name
        if let sub = p.subtitle, !sub.isEmpty { e.subtitle = sub }
        e.pos = Kante_V1_Coord(p.coordinate)
        if let id = p.kanteID { e.kanteID = id }
        return e
    }

    /// What the journey was, line by line: "14:05 – 15:10 · IC 8 → Tram 6", then a line a ride.
    static func description(_ j: Journey) -> String {
        ([j.headline] + j.rides.map { r in
            "\(SwissTime.clock(optional: r.from.expectedDep ?? r.from.timetabledDep)) \(r.from.stopName) → \(SwissTime.clock(optional: r.to.expectedArr ?? r.to.timetabledArr)) \(r.to.stopName) · \(r.line.label)"
        }).joined(separator: "\n")
    }

    /// The link the engine's /s/ page gives: https://kante.omniroute.app/s/<id>.
    static func url(id: String, engine: URL = KanteClient.defaultURL) -> URL {
        engine.appendingPathComponent("s").appendingPathComponent(id)
    }
}
