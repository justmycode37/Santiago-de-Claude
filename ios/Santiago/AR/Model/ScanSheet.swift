import Foundation

/// What Scan says at the bottom of the camera (src/stopvision.ts `renderSheet`): the stop, how it is known, which side, the next
/// ride, its departures and what else it could be.
nonisolated struct ScanSheet: Equatable, Sendable {
    enum Tone: Sendable { case plain, good, warning }

    struct Chip: Hashable, Sendable { var text: String; var strong: Bool }
    struct Line: Hashable, Sendable {
        enum Kind: Sendable { case fact, unsure, route, warning }
        var text: String
        var kind: Kind
        /// A route line that is certain and good.
        var good = false
    }
    struct Other: Identifiable, Hashable, Sendable { var id: Int; var name: String; var mode: PlatformStop.Mode; var metres: Int? }
    struct Photo: Equatable, Sendable { var credit: String; var thumb: URL?; var page: URL? }
    struct Row: Identifiable, Equatable, Sendable {
        var id: String; var time: Date; var late: Int; var line: ShownLine; var to: String
    }

    /// "Recognised", "Nearby", "Check location" …; nil with no stop to show.
    var state: String?
    var tone = Tone.plain
    var uic: Int?
    var edge: Int?
    var mode = PlatformStop.Mode.bus
    var name = ""
    /// "Bus stop · Bay B (probably) · 23 m"
    var detail = ""
    var chips: [Chip] = []
    var lines: [Line] = []
    var departures: [Row] = []
    /// Instead of departures, or under them when they are old.
    var note: String?
    var canRetry = false
    var photo: Photo?
    var others: [Other] = []
    /// With no stop to show: what to do.
    var hint: String?
}

extension ScanSession {
    /// Departures are asked for once a minute.
    func departuresDue(_ uic: Int, _ now: Double) -> Bool {
        let ev = evidence(uic)
        return !ev.departuresBusy && (ev.departuresAt.map { now - $0 > 60 } ?? true)
    }

    func sheet(now: Double, route plan: ScanRoute?, offline: Bool = false, developer: Bool = false) -> ScanSheet {
        var out = ScanSheet()
        let pos = here, clash = conflict.flatMap { fresh($0.at, Self.conflictFreshS, now) ? $0 : nil }
        guard let c = candidates.first else {
            if let clash {
                (out.state, out.tone, out.hint) = ("Check location", .warning, Self.disagree(clash))
            } else if pos != nil {
                out.hint = "No stops within a few hundred metres."
            } else {
                out.hint = position() != nil ? "Waiting for a precise location…"
                    : "Location is off: point the camera at a stop sign and tap it to read the name."
            }
            return out
        }
        let ev = evidence(c.uic), how = clash != nil ? nil : recognised(c, now), seen = edge(c, now), stand = pos != nil ? standing(c, seen) : nil
        var route = plan
        let live = plan.flatMap { r in routeLive.flatMap { $0.key == r.key && $0.found ? $0 : nil } }
        if let e = live?.edge { (route!.edge, route!.exact) = (e, live!.exact) }
        let routeHere = route.map { $0.uic == c.uic } ?? false
        let focus = (routeHere ? route!.edge : nil) ?? stand?.index ?? seen?.index
        func probably(_ on: Bool) -> String { on ? " (probably)" : "" }

        (out.uic, out.edge, out.mode, out.name) = (c.uic, seen?.index, c.stop.mode, c.stop.name)
        out.state = how != nil ? "Recognised" : clash != nil ? "Check location" : pos == nil ? "Possible match" : c.ahead == true ? "Nearby · ahead" : "Nearby"
        out.tone = how != nil ? .good : clash != nil ? .warning : .plain
        var parts = [c.stop.mode.stopWord]
        if let seen, stand?.index == nil, !c.stop.edges[seen.index].ref.isEmpty {
            parts.append("\(c.stop.mode.edgeWord) \(c.stop.edges[seen.index].ref)\(probably(seen.maybe))")
        }
        if pos != nil { parts.append("\(Int(c.distance.rounded())) m") }
        out.detail = parts.joined(separator: " · ")

        if fresh(ev.ocrAt, Self.readFreshS, now), let ocr = ev.ocr, ocr >= 0.72 { out.chips.append(.init(text: "Sign read “\(ev.ocrWhat)”", strong: true)) }
        if let seen, !seen.why.isEmpty {
            out.chips.append(.init(text: seen.why + (seen.why == "Destination read" ? ev.destWhat.map { " “\($0)”" } ?? "" : ""), strong: !seen.maybe))
        }
        if ev.visStreak >= Self.photoFrames { out.chips.append(.init(text: "Looks like its photos", strong: how == .photo)) }
        else if ev.vis != nil, ev.visRel > 0.02 { out.chips.append(.init(text: "Similar to its photos", strong: false)) }
        if c.ahead == true { out.chips.append(.init(text: "In front of the camera", strong: false)) }
        if photosOf(c.uic) == nil { out.chips.append(.init(text: "No reference photos yet", strong: false)) }

        if let clash { out.lines.append(.init(text: Self.disagree(clash), kind: .warning)) }
        if let seen, c.stop.edges.count > 1, !seen.why.isEmpty {
            out.lines.append(.init(text: "You're looking at \(edgeName(c, seen.index))\(probably(seen.maybe)).", kind: .fact))
        }
        if let stand, let i = stand.index, c.stop.edges.count > 1 {
            var t = "You're at \(edgeName(c, i))\(probably(stand.maybe))."
            if let o = stand.other {
                let other = edgeName(c, o)
                t += " \(other.prefix(1).uppercased())\(other.dropFirst()) is across the road."
            }
            out.lines.append(.init(text: t, kind: .fact))
        } else if stand?.unsure == true {
            out.lines.append(.init(text: "Which side of the road you're on is not clear from GPS (±\(Int(pos!.accuracy.rounded())) m). Point the camera at the sign.", kind: .unsure))
        }
        if routeHere, let route {
            out.lines.append(routeLine(c, route, live: live, how: how, stand: stand, seen: seen, clash: clash != nil))
        } else if let route, !route.name.isEmpty {
            out.lines.append(.init(text: "Your \(route.line.isEmpty ? "ride" : route.line) leaves from \(route.name), not from this stop.", kind: .route))
        }

        let deps = ev.departures.map { all in all.filter { d in focus.map { d.edges.contains($0) || (d.edges.isEmpty && c.stop.edges.count == 1) } ?? true } }
        out.departures = (deps ?? []).prefix(4).map { .init(id: $0.id, time: $0.time, late: $0.late, line: $0.line, to: $0.to) }
        if ev.departuresFailed {
            let reason = ev.departuresWhy.map { Self.unavailable("Departures", $0, offline: offline, developer: developer) } ?? "Departures could not be loaded."
            out.note = (deps != nil ? ev.departuresGoodAt.map { "Not updated since \(SwissClock.hm($0)). " } ?? "" : "") + reason
            out.canRetry = ev.departuresWhy != .off
        } else if out.departures.isEmpty { out.note = deps != nil ? "No departures in the next hours." : "Loading departures…" }

        if let p = ev.visPhoto, let vis = ev.vis, vis >= Self.photoMin {
            let links = p.links
            out.photo = .init(credit: "Closest reference photo: \(p.credit)\(p.licence.isEmpty ? "" : ", \(p.licence)")", thumb: links.thumb, page: links.page)
        }
        out.others = candidates.dropFirst().prefix(3).map { .init(id: $0.uic, name: $0.stop.name, mode: $0.stop.mode, metres: pos != nil ? Int($0.distance.rounded()) : nil) }
        return out
    }

    /// "Your 10 to Rüti at 14:05 (arriving in 3 min) leaves from this side of the road: Bay B (towards …)."
    private func routeLine(_ c: Candidate, _ route: ScanRoute, live: RouteLive?, how: How?, stand: Standing?, seen: EdgeGuess?, clash: Bool) -> ScanSheet.Line {
        var text = "Your \(route.line.isEmpty ? "ride" : route.line)"
        if let to = route.to, !to.isEmpty { text += " to \(SignText.shortName(to))" }
        if let t = route.time { text += " at \(SwissClock.hm(t.timeIntervalSince1970))" }
        if live?.state == .approaching, let eta = live?.etaS, eta < 900 { text += " (arriving in \(max(1, Int((eta / 60).rounded()))) min)" }
        else if live?.state == .atStop { text += " (at the stop now)" }
        guard let e = route.edge, c.stop.edges.indices.contains(e) else { return .init(text: text + " leaves from this stop.", kind: .route) }
        let sure = how != nil && route.exact && stand != nil && stand?.maybe == false && !clash
        let side = stand?.index == e, across = stand?.index != nil && stand?.other == e, name = edgeName(c, e)
        if side && stand?.other == nil { text += " leaves from this stop." }
        else if side { text += " leaves from this side of the road\(sure ? "" : " (probably)"): \(name)." }
        else if across {
            text += sure ? " leaves from the other side of the road: \(name). Cross over." : " leaves from \(name), probably on the other side of the road."
        } else { text += " leaves from \(name)\(seen?.index == e ? ", the one you are looking at" : "")." }
        return .init(text: text, kind: sure && across ? .warning : .route, good: sure && side)
    }

    static func disagree(_ k: Conflict) -> String {
        "Sign and location disagree: the sign says “\(k.stop.name)”, \(String(format: "%.1f", k.distance / 1000)) km from your GPS position."
    }

    /// src/dom.ts `serviceUnavailable`.
    static func unavailable(_ service: String, _ why: KanteDown, offline: Bool, developer: Bool) -> String {
        if why == .down, offline { return "No connection. \(service) load once you're back online." }
        return developer ? "\(service) unavailable: the Kante engine is \(why == .off ? "switched off" : "not responding")." : "\(service) unavailable right now."
    }
}
