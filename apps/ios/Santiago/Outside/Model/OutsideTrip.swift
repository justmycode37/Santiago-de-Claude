import Foundation

/// Refresh widget snapshots in the app while its local engine is open.
/// The widget itself never sends station IDs or ride keys anywhere.
nonisolated enum OutsideTrip {
    typealias Lookup = @Sendable (String) async throws -> Kante_V1_Trip?

    static func load(_ j: OutsideJourney, lookup: Lookup) async throws -> [OutsideJourney.Ride?] {
        var out: [OutsideJourney.Ride?] = []
        for r in j.rides {
            try Task.checkCancellation()
            guard let key = r.ask else { out.append(nil); continue }
            let trip = try await lookup(key)
            out.append(trip.flatMap { ride($0, key) })
        }
        return out
    }

    /// Asks for the journeys that need it now, and keeps what came. An ask that failed leaves what was known.
    /// - Returns: what is known of all of them
    static func ask(
        _ store: OutsideStore,
        now: Double,
        lookup: Lookup
    ) async -> [String: OutsideHeard] {
        let heard = store.heard
        for j in OutsideJourney.due(of: store.journeys.map({ $0.with(heard[$0.id]) }), heard: heard, now: now) {
            var h = heard[j.id] ?? OutsideHeard(tried: now)
            h.tried = now
            do {
                let new = try await load(j, lookup: lookup)
                if let all = j.filled(new) {
                    let isWhole = j.isWhole(new, now: now)
                    (h.rides, h.at, h.isPart, h.since) = (all, now, isWhole ? nil : true, isWhole ? nil : j.asOf)
                }
                h.fails = 0
            } catch {
                h.fails += 1
            }
            guard !Task.isCancelled else { break }
            store.keep(h, of: j.id)
        }
        return store.heard
    }

    static func ride(_ t: Kante_V1_Trip, _ ask: String) -> OutsideJourney.Ride? {
        guard t.hasFromSeq, t.hasToSeq,
              let a = t.calls.first(where: { $0.seq == t.fromSeq }),
              let b = t.calls.first(where: { $0.seq == t.toSeq }),
              let dep = a.expectedDep ?? a.timetabledDep, let arr = b.expectedArr ?? b.timetabledArr
        else { return nil }
        let line = ShownLine(t.line, to: t.headsign)
        let platform = QuayText.split(a.quay.label).num, changed = Station.changed(
            from: a.plannedLabel,
            to: a.quay.label
        )
        return OutsideJourney.Ride(
            label: line.label, category: line.category, number: line.number, operator: line.operator,
            toward: t.headsign, from: a.stopName, to: b.stopName, dep: Double(dep), arr: Double(arr),
            late: max(0, a.lateMinutes(arrival: false)), lateArr: max(0, b.lateMinutes(arrival: true)),
            platform: platform.isEmpty ? nil : platform,
            planned: changed ? QuayText.split(a.plannedLabel).num : nil,
            kind: OutsideDeparture.Kind(rawValue: QuayText.Kind(line).rawValue) ?? .platform,
            trouble: t.cancelled ? .cancelled : a.skipped ? .from : b.skipped ? .to : nil,
            skipsBoth: a.skipped && b.skipped ? true : nil, isLive: t.isLive ? true : nil, ask: ask
        )
    }
}

nonisolated enum OutsideBoard {
    static func departures(_ response: Kante_V1_DeparturesResponse) -> [OutsideDeparture] {
        DepartureBoard.board(response).map { d in
            OutsideDeparture(
                dep: d.api.dep, aimed: d.api.aimedDep, live: d.api.live, cancelled: d.cancelled,
                category: d.line.category, number: d.line.number, operator: d.line.operator,
                to: d.towards, platform: d.platform, planned: d.plannedPlatform,
                kind: OutsideDeparture.Kind(rawValue: d.kind.rawValue) ?? .platform,
                isSigned: !d.headsign.isEmpty
            )
        }
    }

    static func load(_ stop: OutsideStop, client: KanteClient) async -> Result<[OutsideDeparture], Error> {
        await load(stop) { station in
            try await client.nearbyDepartures(.with { $0.station = station; $0.limit = 200 })
        }
    }

    static func load(
        _ stop: OutsideStop,
        lookup: @Sendable (String) async throws -> Kante_V1_DeparturesResponse
    ) async -> Result<[OutsideDeparture], Error> {
        for station in stop.stations {
            do { return .success(departures(try await lookup(station))) }
            catch let error as KanteError
                where error.code == KanteError.notFound || error.code == KanteError.invalidArgument
            {
                continue
            } catch { return .failure(error) }
        }
        return .failure(OutsideBoardError.unknownStop)
    }
}
