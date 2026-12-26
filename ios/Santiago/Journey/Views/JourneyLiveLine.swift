import CoreLocation
import SwiftUI

/// What the head of a journey says instead of when to leave, while there is more to say (`liveParts` of src/app/live-line.ts without `following`):
/// "190 m to Platform 9 · [RE 1] in 4 min", "[IC 5] Get off at Bern · 3 stops · 12:31", "Missed [S1]? It left at 12:04".
struct JourneyLiveLine: View {
    private enum Part { case text(String), badge(ShownLine), late(Int), moved(String) }
    private let guidance: Guidance
    private let parts: [Part]
    private let size: CGFloat, tracking: CGFloat

    init(_ g: Guidance, on trip: JourneyTimeline?, size: CGFloat = 16, tracking: CGFloat = 0) { (guidance, parts, self.size, self.tracking) = (g, Self.parts(g, on: trip), size, tracking) }

    var body: some View {
        let isAlight = guidance.kind != .trouble && guidance.alight
        WrapLayout(spacing: 6, lineSpacing: 2) {
            ForEach(Array(parts.enumerated()), id: \.offset) { _, part in
                switch part {
                case .text(let s): Text(line: s).fixedSize(horizontal: false, vertical: true)
                case .badge(let line): LineBadge(line, size: .small)
                case .late(let minutes): DelayText(minutes: minutes)
                case .moved(let s): Text(line: s).foregroundStyle(Palette.warn)
                }
            }
        }
        .sheetType(size, 700, tracking: tracking)
        .monospacedDigit()
        .foregroundStyle(guidance.kind == .trouble ? Palette.alarm : Palette.ink)
        .padding(.horizontal, isAlight ? 8 : 0).padding(.vertical, isAlight ? 2 : 0)
        .background { if isAlight { RoundedRectangle(cornerRadius: 8, style: .circular).fill(Palette.brandTint) } }
        .padding(.leading, isAlight ? -8 : 0)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: guidance.spoken))
    }

    private static func parts(_ g: Guidance, on trip: JourneyTimeline?) -> [Part] {
        let place = g.place ?? "", away = g.metres.map(JourneyTimeline.distance) ?? ""
        switch g.action {
        case .offRoute: return [.text("\(g.title) · \(String(localized: "\(away) away"))")]
        case .missed: return with(g.line) { String(localized: "Missed \($0)?") } + [.text(g.departureText ?? "")]
        case .cancelled: return with(g.line) { String(localized: "\($0) is cancelled") }
        case .skipped: return with(g.line) { String(localized: "\($0) no longer stops at \(place)") }
        case .noTime:
            return [.text("\(g.title) ·")] + with(g.line) { line in
                switch g.departure {
                case .left(let t): String(localized: "\(line) left \(Guidance.clock(t))")
                case .wasDue(let t): String(localized: "\(line) was due \(Guidance.clock(t))")
                case .leaves(let t): String(localized: "\(line) leaves \(Guidance.clock(t))")
                case nil: line
                }
            }
        case .walk, .wait:
            guard let line = g.line else { return [.text(String(localized: "\(away) to \(place.isEmpty ? String(localized: "your destination") : place)"))] }
            // (the platform, however far it is)
            let to = g.second ?? place, moved = g.movedText.map { [Part.moved("· \($0)")] } ?? []
            return [.text("\(g.action == .wait ? String(localized: "At \(to)") : String(localized: "\(away) to \(to)")) ·"), .badge(line), .text(g.leaves ?? ""), .late(g.late >= 2 ? g.late : 0)] + moved
        case .ride, .alight:
            // (its whole name, with the town)
            let stop = trip.flatMap { t in g.step.flatMap { t.steps[$0].ride }.map { t.rides[$0].to.stopName } } ?? place, badge = g.line.map { [Part.badge($0)] } ?? []
            if g.stops == 1 { return badge + [.text("\(String(localized: "Next stop: \(stop)")) · \(String(localized: "get off"))")] }
            let off = String(localized: "Get off at \(stop)")
            guard g.action == .ride else { return badge + [.text(off)] }
            return badge + [.text("\(off) · \([g.stopsText, g.arrivesAt.map(Guidance.clock)].compactMap { $0 }.joined(separator: " · "))"), .late(g.late >= 2 ? g.late : 0)]
        case .arrived, .ended: return [.text(g.title)]
        }
    }
    /// A sentence with the line's badge where its name stands, in every language.
    private static func with(_ line: ShownLine?, _ sentence: (String) -> String) -> [Part] {
        guard let line else { return [.text(sentence(""))] }
        let mark = "\u{FFFC}", halves = sentence(mark).components(separatedBy: mark).map { $0.trimmingCharacters(in: .whitespaces) }
        return halves.enumerated().flatMap { n, s in (n > 0 ? [Part.badge(line)] : []) + (s.isEmpty ? [] : [.text(s)]) }
    }
}

/// The traveller on the journey that is looked at, before they press Start: by their position where it is on the way.
extension TripFollower {
    init(lookedAt trip: JourneyTimeline, own: FollowedTrip?, options: Options, fixes: [CLLocation], now: Double) {
        self.init(trip, options: options, destination: own?.to.coordinate, startsElsewhere: own?.startsHere == false)
        for l in fixes { look(l, now: now) }
    }
    mutating func look(_ l: CLLocation, now: Double) { if let fix = LiveFix(l) { _ = note(fix, now: now) } }
}
