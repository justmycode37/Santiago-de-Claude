// LOGIC_TEST
import CoreLocation
import Foundation
import simd
import Testing
@testable import Santiago

/// Real answers of the engine, one after the other, played as the map plays them (docs/map.md, "None inside another"): how trains lie to each other and hold together at busy stations.
nonisolated enum BusyStation {
    /// The answers as they came: when, and what they said of the trains round the station.
    static func read(_ data: Data) throws -> [(at: Double, answer: Kante_V1_VehiclesResponse)] {
        let raw = try (data as NSData).decompressed(using: .lzma) as Data
        var out: [(Double, Kante_V1_VehiclesResponse)] = [], i = 0
        while i + 12 <= raw.count {
            let at = raw.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: i, as: Double.self) },
                n = Int(raw.withUnsafeBytes { $0.loadUnaligned(
                    fromByteOffset: i + 8,
                    as: UInt32.self
                ) })
            out.append((at, try Kante_V1_VehiclesResponse(serializedBytes: raw.subdata(in: i + 12 ..< i + 12 + n))))
            i += 12 + n
        }
        return out
    }

    /// For looking: a line whose cuts are told one by one.
    private static let watched = ProcessInfo.processInfo.environment["SANTIAGO_WATCH"]
    static let tracks: RailTracks? = (try? RepoFiles.data("apps/ios/Santiago/Resources/Data/Map/rails.bin"))
        .flatMap { RailTracks($0) }
    static let facts: RailFacts = {
        func file(_ name: String) -> Data? {
            try? RepoFiles.data("apps/ios/Santiago/Resources/Data/Map/\(name).bin")
        }
        return tracks.map { t in RailFacts(
            speeds: file("rail-speeds").flatMap { RailSpeeds($0, for: t) },
            platforms: file("platform-tracks").flatMap { PlatformTracks($0, for: t) }
        ) } ?? RailFacts()
    }()
    static let tunnels: RailTunnels? = {
        func file(_ name: String) -> String? {
            (try? RepoFiles.data("apps/ios/Santiago/Resources/Data/Map/\(name).txt"))
                .map { String(
                    decoding: $0,
                    as: UTF8.self
                ) }
        }
        return file("rail-tunnels").map { RailTunnels(text: $0, open: file("open-tracks") ?? "") }
    }()

    struct Found {
        /// Seconds two trains lie in each other, by the two.
        var inside: [String: Double] = [:], cut: [String: Double] = [:], told: [String] = []
        /// Metres between two coaches of one train beside what their coupling has, at most, and whose.
        var torn = (metres: 0.0, whose: "")
        /// Metres a coach is longer or shorter than it is, at most, and whose: round a sharp corner of a way it is a little.
        var bent = (metres: 0.0, whose: "")
        /// Metres a coach has gone in a step beside what its speed says, at most, and whose.
        var leapt = 0.0, leaps: [String] = []
        /// Seconds a train is shown more than 100 m behind where its times have it, as another one is in its way, and how far at most.
        var held = 0.0, back = (metres: 0.0, whose: "")
        var trains = Set<String>(), seconds = 0.0
        var total: Double { inside.values.reduce(0, +) }
    }

    /// - Parameter step: seconds between two pictures
    static func play(
        _ answers: [(at: Double, answer: Kante_V1_VehiclesResponse)],
        step dt: Double,
        look: Double = 1
    ) async throws -> Found {
        let tracks = try #require(tracks), ways = TrackWays(facts: { _ in facts }) { tracks }, layout = VehicleLayout(),
            makes = VehicleMakes(roster: { VehicleRoster.shared })
        layout.tunnels = tunnels
        var found = Found(), list: [MapVehicle] = [], k = 0
        guard let first = answers.first, let last = answers.last else { return found }
        var t = first.at, looked = -Double.infinity, before: [String: [CLLocationCoordinate2D]] = [:],
            tellsBefore: [String: String] = [:]
        // (the engine's clock, of the first answer)
        let ahead = Double(first.answer.t) - first.at
        while t < last.at {
            while k < answers.count, answers[k].at <= t {
                let a = answers[k].answer
                let hops = await ways.lay(a.vehicles.map { VehicleHop($0, t: Double(a.t)).likely($0) })
                list = MapVehicle.merge(list, zip(a.vehicles, hops).map { v, hop in
                    MapVehicle(
                        id: v.tripKey,
                        hop: hop,
                        make: makes.of(
                            mode: v.line.mode,
                            category: v.line.category,
                            operator: v.line.operator,
                            name: v.line.name,
                            near: v.point.coordinate,
                            trip: v.tripKey
                        ),
                        line: ShownLine(v.line, to: v.headsign),
                        headsign: v.headsign
                    )
                })
                layout.keep(Set(list.map(\.id)))
                k += 1
            }
            // (without an answer for so long the map drops them all)
            if k > 0, t - answers[k - 1].at > VehicleLook.dropAfter, !list.isEmpty { list = []; layout.keep([]) }
            layout.step(list, at: t + ahead, clock: t)
            let placed = layout.place(list, clock: t) { _, _ in .yes }
            defer { t += dt }
            found.seconds += dt
            if t - looked >= look - 0.001 {
                looked = t
                see(placed, layout.cuts, look, t - first.at, &found)
            }
            let last = before
            before = [:]
            for p in placed {
                guard let cars = p.cars, p.shown.strength == 1 else { continue }
                let now = cars.flatMap { [$0.0, $0.1] }
                // (one that turns round lies where it lay, its first coach is the last one now)
                func gone(_ was: [CLLocationCoordinate2D]) -> Double {
                    zip(was, now).map { LiveGeo.distM($0, $1) }
                        .max() ?? 0
                }
                if let was = last[p.vehicle.id], was.count == now.count, case let far = min(
                    gone(was),
                    gone(was.reversed())
                ), case let more = far - max(p.speed, p.shown.speed) * dt - 1, more > 10 {
                    found.leaps
                        .append(
                            "\(Int(more)) m at \(Int(t - first.at)) s: \(told(p)), hop \(p.shown.hop.nextSeq) dep \(Int(p.shown.hop.dep - t - ahead)) arr \(Int(p.shown.hop.arr - t - ahead)); before \(tellsBefore[p.vehicle.id] ?? "")"
                        )
                    found.leapt = max(found.leapt, more)
                }
                tellsBefore[p.vehicle.id] = "\(told(p)), hop \(p.shown.hop.nextSeq) dep \(Int(p.shown.hop.dep - t - ahead)) arr \(Int(p.shown.hop.arr - t - ahead))"
                before[p.vehicle.id] = now
            }
        }
        return found
    }

    private static func told(_ p: VehicleLayout.Placed, briefly: Bool = false) -> String {
        let h = p.shown.hop
        if briefly {
            return "\(p.vehicle.line.name) \(p.vehicle.headsign) \(String(format: "%.3f,%.3f", p.middle.latitude, p.middle.longitude)) \(h.standing ? "stands" : "moves")"
        }
        return "\(p.vehicle.line.name) \(p.vehicle.headsign) \(String(format: "%.5f,%.5f", p.middle.latitude, p.middle.longitude)) \(h.standing ? "stands" : "f \(String(format: "%.3f", p.shown.f)) of \(Int(h.way?.motion?.lenM ?? 0)) m") \(Int(p.speed * 3.6)) km/h seen \(p.seen) of \(p.vehicle.make.parts.count)"
    }

    private static func see(
        _ placed: [VehicleLayout.Placed],
        _ cuts: [String: VehicleLayout.Cut],
        _ dt: Double,
        _ at: Double,
        _ found: inout Found
    ) {
        for p in placed {
            guard let cars = p.cars else { continue }
            found.trains.insert(p.vehicle.id)
            let back = p.shown.strength == 1 ? LiveGeo.distM(p.middle, p.shown.coordinate) : 0
            if back > 100 { found.held += dt }
            if back > found.back.metres { found.back = (back, "\(told(p)) at \(at)") }
            if p.seen.count < cars.count {
                let by = placed
                    .first { $0.vehicle.id != p.vehicle.id && cuts[p.vehicle.id]?.by.contains($0.vehicle.id) == true }
                found
                    .cut["\(told(p, briefly: true)) for \(by.map { told($0, briefly: true) } ?? "-")", default: 0] += dt
                if let watched,
                   p.vehicle.line.name.filter({ $0 != " " })
                       .contains(watched)
                {
                    print(
                        "BUSY      \(Int(at)) s: \(told(p)) arr \(Int(p.shown.hop.arr) % 86400) dep \(Int(p.shown.hop.dep) % 86400) back \(Int(LiveGeo.distM(p.middle, p.shown.coordinate))) – \(by.map { "\(told($0)) arr \(Int($0.shown.hop.arr) % 86400) dep \(Int($0.shown.hop.dep) % 86400)" } ?? "-")"
                    )
                }
            }
            for i in cars.indices.dropFirst() {
                // (on the inside of a curve they are nearer to each other than the way between them is long)
                let off = LiveGeo.distM(cars[i - 1].1, cars[i].0) - p.vehicle.make.gap
                if off > found.torn.metres { found.torn = (off, "\(told(p)) at \(at)") }
            }
            for (i, c) in cars.enumerated()
                where abs(LiveGeo.distM(c.0, c.1) - p.vehicle.make.parts[i]) > found.bent.metres
            { found.bent = (
                abs(LiveGeo.distM(c.0, c.1) - p.vehicle.make.parts[i]),
                "coach \(i) of \(told(p)) at \(at)"
            ) }
        }
        for (n, a) in placed
            .enumerated()
        { for b in placed.dropFirst(n + 1) where a.shown.strength > 0.5 && b.shown.strength > 0.5 {
            guard LiveGeo.distM(a.middle, b.middle) < (a.vehicle.make.length + b.vehicle.make.length) / 2 + 5,
                  let x = a.cars, let y = b.cars else { continue }
            var isIn = false
            for i in a.seen where !isIn { for j in b.seen where !isIn {
                let n = max(2, Int(LiveGeo.distM(x[i].0, x[i].1) / 2))
                guard LiveGeo.distM(x[i].0, y[j].0) < 60 else { continue }
                for k in 1 ..< n where !isIn {
                    let u = Double(k) / Double(n), c = CLLocationCoordinate2D(
                        latitude: x[i].0.latitude + (x[i].1.latitude - x[i].0.latitude) * u,
                        longitude: x[i].0.longitude + (x[i].1.longitude - x[i].0.longitude) * u
                    )
                    guard LiveGeo.project(c, onSegment: y[j].0, y[j].1)
                        .d < (a.vehicle.make.width + b.vehicle.make.width) / 2 - 0.5 else { continue }
                    // (one over the other)
                    if let p = a.ride?.sea(at: (a.along[i].0 + a.along[i].1) / 2),
                       let q = b.ride?.sea(at: (b.along[j].0 + b.along[j].1) / 2), abs(p - q) > 3.5 { continue }
                    isIn = true
                }
            } }
            if isIn {
                let pair = "\(a.vehicle.line.name) \(a.vehicle.headsign) – \(b.vehicle.line.name) \(b.vehicle.headsign)"
                found.inside[pair, default: 0] += dt
                found.told.append("\(Int(at)) s: \(told(a)) – \(told(b))")
            }
        } }
    }
}

struct VehicleBusyTests {
    init() throws {
        try RulesDoor.open()
    }

    /// Nine minutes of the morning of 28 December 2026: no train stands in another, none is torn apart, and none has coaches left out, but for a moment where two come towards each other in a throat.
    @Test(arguments: [
        "bern",
        "zuerich",
        "olten",
        "luzern",
        "basel",
        "lausanne"
    ]) func noneInsideAnother(station: String) async throws {
        let r = try await BusyStation.play(
            BusyStation.read(RepoFiles.data("apps/ios/SantiagoTests/Fixtures/stations/\(station).xz")),
            step: 1
        )
        #expect(r.trains.count > 5 && r.seconds > 400)
        #expect(r.total <= 3, "\(r.told)")
        #expect(r.torn.metres < 0.5, "\(r.torn)")
        #expect(r.bent.metres < 2, "\(r.bent)")
        #expect(r.leapt < 30, "\(r.leaps)")
        #expect(r.cut.values.reduce(0, +) <= 15, "\(r.cut)")
    }

    /// For looking: the tracks beside the boarding points of some lines, and which one each has been given.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["SANTIAGO_WHO"] != nil)) func tellsTracks() async throws {
        let env = ProcessInfo.processInfo.environment,
            who = Set(env["SANTIAGO_WHO"]!.split(separator: ",").map(String.init)),
            tracks = try #require(BusyStation.tracks), net = TrackNet(
                tracks,
                BusyStation.facts
            )
        var seen = Set<String>()
        for (_, a) in try BusyStation
            .read(Data(contentsOf: URL(fileURLWithPath: env["SANTIAGO_AT"]!)))
        {
            for v in a.vehicles
                where who.contains(v.line.name.filter { $0 != " " }) || who.contains(v.line.category + v.line.name)
            {
                let h = VehicleHop(v, t: Double(a.t)), l = net.lay(h)
                guard seen.insert("\(v.line.name) \(v.headsign) \(h.from) \(h.to)").inserted else { continue }
                func near(_ c: CLLocationCoordinate2D) -> String {
                    tracks.places(near: c, room: 12).map { p in
                        "\(p.line): \(String(format: "%.1f", p.away)) m at \(tracks.points(of: p.line)[tracks.points(of: p.line).startIndex + p.point].z / 20)"
                    }.joined(separator: ", ")
                }
                func ends(_ w: HopWayData?) -> String {
                    guard let w, let p = w.path, let a = p.line.points.first,
                          let b = p.line.points.last else { return "-" }
                    return "\(w.start)…\(w.end) \(p.side.map { "led \($0.from != nil ? "from" : "") \($0.to != nil ? "to" : "")" } ?? "not led") from [\(w.start <= 0 ? near(a) : "")] to [\(w.end >= 1 ? near(b) : "")]"
                }
                print(
                    "BUSY \(v.line.name) \(v.headsign) \(h.standing ? "stands" : "goes") quay \(h.from.latitude),\(h.from.longitude) [\(near(h.from))] to [\(near(h.to))]"
                )
                print("BUSY    behind \(ends(l.behind))")
                print("BUSY    now \(ends(l.way))")
                print("BUSY    next \(ends(l.onward?.way))")
            }
        }
    }

    /// For measuring: the times the app makes of single vehicles, `<name>.rows` in a folder (seconds of the answer, the length and the message of each), written beside them as `<name>.out`: when each
    /// leaves and arrives, and does on the hop after it.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["SANTIAGO_TIMES"] != nil)) func tellsTimes() async throws {
        let folders = ProcessInfo.processInfo.environment["SANTIAGO_TIMES"]!.split(separator: ",")
            .map { URL(fileURLWithPath: String($0)) }
        let files = try folders.flatMap { try FileManager.default.contentsOfDirectory(
            at: $0,
            includingPropertiesForKeys: nil
        ).filter { $0.pathExtension == "rows" } }
        try await withThrowingTaskGroup(of: Void.self) { g in
            for f in files { g.addTask { try await Self.tellTimes(f) } }
            try await g.waitForAll()
        }
    }
    @concurrent private nonisolated static func tellTimes(_ f: URL) async throws {
        let raw = try Data(contentsOf: f), tracks = try #require(BusyStation.tracks),
            ways = TrackWays(facts: { _ in BusyStation.facts }) { tracks }
        var hops: [VehicleHop] = [], i = 0, out = Data()
        while i + 12 <= raw.count {
            let t = raw.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: i, as: Double.self) },
                n = Int(raw.withUnsafeBytes { $0.loadUnaligned(
                    fromByteOffset: i + 8,
                    as: UInt32.self
                ) }), v = try Kante_V1_Vehicle(serializedBytes: raw.subdata(in: i + 12 ..< i + 12 + n))
            hops.append(VehicleHop(v, t: t).likely(v))
            i += 12 + n
        }
        for k in stride(from: 0, to: hops.count, by: 200) { for h in await ways.lay(Array(hops[k ..< min(
            hops.count,
            k + 200
        )])) {
            for x in [h.dep, h.arr, h.onward?.dep ?? 0, h.onward?.arr ?? 0] {
                withUnsafeBytes(of: x) { out.append(contentsOf: $0) }
            }
        } }
        try out.write(to: f.deletingPathExtension().appendingPathExtension("out"))
    }

    /// For measuring: how long the first trains of an answer wait for their tracks, and those of the next answer.
    @Test(.enabled(if: ProcessInfo.processInfo
            .environment["SANTIAGO_FIRST"] != nil)) func tellsHowLongTheFirstTake() async throws
    {
        let all = try BusyStation
            .read(Data(contentsOf: URL(fileURLWithPath: ProcessInfo.processInfo.environment["SANTIAGO_FIRST"]!))),
            tracks = try #require(BusyStation.tracks), facts = BusyStation.facts
        for _ in 0 ..< 5 {
            let ways = TrackWays(facts: { _ in facts }) { tracks }
            var said: [String] = []
            // (the net is there: it is read before the first answer comes, `getReady`)
            await ways.getReady()
            for (_, a) in all.prefix(3) {
                let hops = a.vehicles.map { VehicleHop($0, t: Double(a.t)).likely($0) }, from = ContinuousClock.now
                _ = await ways.lay(hops)
                said.append("\(hops.count) in \((ContinuousClock.now - from) / .milliseconds(1)) ms")
            }
            print("BUSY first", said.joined(separator: ", "))
        }
    }

    /// For measuring: a folder of longer recordings.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["SANTIAGO_BUSY"] != nil)) func measures() async throws {
        let folder = URL(fileURLWithPath: ProcessInfo.processInfo.environment["SANTIAGO_BUSY"]!)
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "xz" },
            dt = Double(ProcessInfo.processInfo.environment["SANTIAGO_STEP"] ?? "") ?? 0.5
        let all = try await withThrowingTaskGroup(of: (URL, BusyStation.Found).self) { g in
            for f in files {
                g.addTask { (f, try await BusyStation.play(BusyStation.read(Data(contentsOf: f)), step: dt)) }
            }
            return try await g.reduce(into: []) { $0.append($1) }
        }
        for (f, r) in all.sorted(by: { $0.0.path < $1.0.path }) {
            print(
                "BUSY \(f.lastPathComponent): \(Int(r.seconds)) s, \(r.trains.count) trains, in each other \(Int(r.total)) s, torn \(r.torn), bent \(r.bent), leapt \(r.leapt), held \(Int(r.held)) s, \(r.back)"
            )
            for (k, s) in r.inside.sorted(by: { $0.value > $1.value }).prefix(12) { print("BUSY    \(Int(s)) s \(k)") }
            for x in r.leaps.prefix(15) { print("BUSY   leap \(x)") }
            print("BUSY   cut \(Int(r.cut.values.reduce(0, +))) s")
            for (k, s) in r.cut.sorted(by: { $0.value > $1.value }).prefix(25) { print("BUSY    cut \(Int(s)) s \(k)") }
            for (n, x) in r.told.enumerated() where n % max(1, r.told.count / 12) == 0 { print("BUSY      \(x)") }
        }
    }
}
