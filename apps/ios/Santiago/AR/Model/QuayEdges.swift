import Foundation

/// Which of a stop's edges each of the engine's quays is (apps/web/src/engine-departures.ts `edgesOfQuays`): by name, else by place.
nonisolated enum QuayEdges {
    static func map(_ st: PlatformStop, _ quays: [Kante_V1_Quay]) -> [String: [Int]] {
        var out: [String: [Int]] = [:], named: [(key: String, quays: [Kante_V1_Quay])] = [], loose: [Kante_V1_Quay] = []
        func metres(_ i: Int, _ q: Kante_V1_Quay) -> Double {
            GuidanceMath.distance(
                st.edges[i].coordinate,
                q.pos.coordinate
            )
        }
        for q in quays {
            if q.precision == .station { out[q.id] = []; continue }
            let key = PlatformPack.platformKey(q.label)
            if !key.isEmpty, st.edges.contains(where: { $0.key == key }) {
                if let i = named.firstIndex(where: { $0.key == key }) { named[i].quays.append(q) } else { named.append((
                    key,
                    [q]
                )) }
            } else { loose.append(q) }
        }
        for q in loose {
            let pool = q.precision == .edge ? st.edges.indices.filter { st.edges[$0].key.isEmpty }.map { (
                i: $0,
                d: metres($0, q)
            ) }.sorted { $0.d < $1.d } : []
            out[q.id] = pool.filter { $0.d <= 9 && $0.d <= pool[0].d + 1.5 }.map(\.i)
        }
        for (key, qs) in named {
            let same = st.edges.indices.filter { st.edges[$0].key == key }
            func home(_ q: Kante_V1_Quay) -> Int {
                same.dropFirst()
                    .reduce(same[0]) { metres($1, q) < metres($0, q) ? $1 : $0 }
            }
            let apart = same.count > 1 && qs.allSatisfy { $0.precision == .edge && metres(home($0), $0) <= 25 }
            let homes = apart ? Set(qs.map(home)) : [], served = same.filter(homes.contains)
            func servedNear(_ e: Int) -> Int {
                served.contains(e) ? e : served.dropFirst().reduce(served[0]) { a, b in
                    GuidanceMath.distance(st.edges[b].coordinate, st.edges[e].coordinate) < GuidanceMath.distance(
                        st.edges[a].coordinate,
                        st.edges[e].coordinate
                    ) ? b : a
                }
            }
            for q in qs { out[q.id] = apart ? same.filter { servedNear($0) == home(q) } : same }
        }
        return out
    }

    /// The engine's departures at a stop, as Scan lists them: soonest first, without the cancelled ones.
    static func departures(_ st: PlatformStop, _ res: Kante_V1_DeparturesResponse) -> [ScanDeparture] {
        let edges = map(st, res.quays)
        return res.departures.filter { !$0.cancelled }.sorted { $0.dep < $1.dep }.map { d in
            ScanDeparture(id: "\(d.tripID)|\(d.serviceDate)|\(d.seq)", time: Date(kante: d.dep),
                          late: d.live && d.hasAimedDep ? max(0, (Int(d.dep) - Int(d.aimedDep)) / 60) : 0,
                          line: ShownLine(d.line, to: d.headsign), to: d.headsign, edges: edges[d.quayID] ?? [])
        }
    }
}
