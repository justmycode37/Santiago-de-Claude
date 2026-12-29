// LOGIC_TEST
import CoreLocation
import XCTest
@testable import Santiago

/// What this app shows of the example trips that the website and the Android app must show the same way. The app asks its own question and says
/// the answer in its own words; the engine's answers are the stored ones. What to do when it fails: shared/example-trips/README.md.
final class ExampleTripsTests: XCTestCase {
    private static let folder = "shared/example-trips/", app = "ios"

    func testEveryExampleIsThere() throws {
        let made = try names()
        XCTAssertGreaterThan(made.count, 20)
        #if targetEnvironment(simulator) || os(macOS)
            let there = try FileManager.default.contentsOfDirectory(
                at: RepoFiles.root.appendingPathComponent(Self.folder),
                includingPropertiesForKeys: [.isDirectoryKey]
            )
            .filter { try $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true }
            .map(\.lastPathComponent).sorted()
            XCTAssertEqual(made, there)
        #endif
    }

    func testEveryExampleIsShownAsInTheOtherApps() async throws {
        let known = try RepoFiles.json(Self.folder + "known-differences.json", as: [String: Known].self)
        for name in try names() {
            let x = try Example(name)
            do {
                // (a line each: the script that runs this on the Mac shows only lines that say "error:")
                for d in Self
                    .differences(try x.shows(known), try await shown(x)) { XCTFail("\(name): must show | shows: \(d)") }
            } catch { XCTFail("\(name): \(error)") }
        }
    }

    func testAChangeIsNoticed() throws {
        let must = try Example("one-change").shows(try RepoFiles.json(
            Self.folder + "known-differences.json",
            as: [String: Known].self
        ))
        var shows = must
        XCTAssertTrue(shows.change(["trips", "0", "leaves"]) { _ in .text("08:11") })
        XCTAssertTrue(shows.change(["opened", "steps", "3", "spare"]) { _ in nil })
        XCTAssertEqual(
            Self.differences(must, shows),
            ["opened.steps.3.spare: 8 min to spare | nothing", "trips.0.leaves: 08:10 | 08:11"]
        )
    }

    // MARK: The files

    private func names() throws -> [String] {
        struct Made: Decodable { let examples: [String] }
        return try RepoFiles.json(Self.folder + "made.json", as: Made.self).examples
    }
    /// A difference that is known (known-differences.json).
    private struct Known: Decodable {
        struct Rule: Decodable { let app: String, at: String, shows: Plain }
        let always: [Rule]?
    }

    private struct Example {
        struct End: Decodable {
            let name: String, at: [Double], id: String?, stayMin: Int?
            var end: JourneyEnd { JourneyEnd(title: name, latitude: at[0], longitude: at[1], kanteID: id) }
        }
        struct File: Decodable {
            struct Later: Decodable { let now: String }
            struct Difference: Decodable { let app: String, at: String, shows: Plain }
            let now: String, from: End, to: End, via: [End]?, leave: String?, arrive: String?, settings: Settings?,
                later: Later?, open: Plain?
            let shows: Plain, differs: [Difference]?, own: [String: [String: Plain]]?
        }
        struct Refusal: Decodable { let code: Int, message: String }
        let name: String, file: File, asked: [Kante_V1_PlanRequest], answers: [Kante_V1_PlanResponse],
            news: [Kante_V1_Trip], fresh: Kante_V1_RefreshResponse?, refused: Refusal?

        init(_ name: String) throws {
            self.name = name
            let path = ExampleTripsTests.folder + name + "/"
            file = try RepoFiles.json(path + "example.json")
            func all<T>(_ kind: String, _ read: (Data) throws -> T) throws -> [T] {
                var out: [T] = []
                while let d = try? RepoFiles.data("\(path)\(kind)-\(out.count + 1).bin") { out.append(try read(d)) }
                return out
            }
            asked = try all("question") { try Kante_V1_PlanRequest(serializedBytes: $0) }
            answers = try all("answer") { try Kante_V1_PlanResponse(serializedBytes: $0) }
            news = try all("news") { try Kante_V1_Trip(serializedBytes: $0) }
            fresh = try all("fresh") { try Kante_V1_RefreshResponse(serializedBytes: $0) }.first
            refused = try? RepoFiles.json(path + "refused.json")
            guard !asked.isEmpty, refused != nil ? answers.isEmpty : answers.count == asked.count,
                  (file.later != nil) == !news.isEmpty,
                  (file.later != nil) == (fresh != nil) else { throw Wrong("its files are not all there") }
        }

        static func time(_ s: String) throws -> Date {
            let p = s.split(separator: " ").map(String.init)
            guard p.count == 2, let at = SwissTime.moment(date: p[0], time: p[1]) else { throw Wrong("no time: \(s)") }
            return at
        }

        /// What every app must show, with what this one is known to show otherwise.
        func shows(_ known: [String: Known]) throws -> Plain {
            var out = file.shows
            for rule in known.values.flatMap({ $0.always ?? [] }) where rule.app == ExampleTripsTests.app {
                switch rule.shows {
                case .text("*"): continue // (something of its own, which stands in "own")
                case .map(let words): out
                    .change(rule.at.keys, missing: false) { was in was.flatMap { w in
                        words[w.description].map { $0 == .null ? nil : $0 } ?? w
                    } }
                default: out.change(rule.at.keys, missing: false) { _ in nil }
                }
            }
            let own = (file.differs ?? []).filter { $0.app == ExampleTripsTests.app }
                .map { ($0.at, $0.shows) } + (file.own?[ExampleTripsTests.app] ?? [:]).map { (
                    $0.key,
                    $0.value
                ) }
            for (at, shows) in own
                where !out
                .change(at.keys, { _ in
                    shows == .null ? nil : shows }) { throw Wrong("there is no \(at) in \"shows\"") }
            return out
        }
    }
    nonisolated private struct Wrong: Error,
        CustomStringConvertible
    { let description: String; init(_ s: String) {
        description = s
    } }

    // MARK: What the app shows

    private func shown(_ x: Example) async throws -> Plain {
        let f = x.file, settings = f.settings ?? Settings(), when = try Example.time(f.arrive ?? f.leave ?? ""),
            from = f.from.end, to = f.to.end
        let via = JourneyVia.chain((f.via ?? []).map { JourneyVia(place: $0.end, stayS: ($0.stayMin ?? 0) * 60) })
        let request = JourneyPlanning.request(
            from: from.coordinate,
            to: to.coordinate,
            toKanteID: to.kanteID,
            at: when,
            arriveBy: f.arrive != nil,
            options: settings.planOptions,
            via: via
        )
        let asked = x.asked, answers = x.answers, refused = x.refused
        let planner = JourneyPlanner(plan: { q in
            guard let n = asked.firstIndex(of: q)
            else { throw Wrong("the app asks the engine something else than what is stored: \(q)") }
            if let refused { throw KanteError(
                reason: .refused,
                code: refused.code,
                message: "engine: \(refused.message)"
            ) }
            return answers[n]
        })
        guard let found = try await planner.journeys(request, lessOutside: settings.lessOutside)
        else { return .map(["trips": .text("none")]) }

        var now = try Example.time(f.now)
        func steps(_ j: Journey) -> JourneyTimeline {
            JourneyTimeline(
                j,
                destination: to.title,
                via: j.viaLeftOut ? nil : via,
                extraMin: settings.extraChangeMin
            )
        }
        var list = found.list.map(steps)
        let walk = found.walk.map(steps)
        if let later = f.later {
            now = try Example.time(later.now)
            // What the engine says of them is stored in the order of its answers, its trains are the news.
            let order = x.answers.flatMap(\.journeys).map(\.id)
            for i in list.indices {
                // (only what the app asks for by itself: `JourneyStore.poll`)
                guard let q = list[i].question(now: now.timeIntervalSince1970) else { continue }
                guard var answer = x.fresh, answer.said.count == order.count,
                      let n = order.firstIndex(of: list[i].journey.id)
                else { throw Wrong("nothing is stored of \(list[i].journey.id) after the news") }
                (answer.trips, answer.said) = (x.news, [answer.said[n]])
                list[i].take(answer, to: q, at: now)
            }
        }
        var c = SheetContext(now: now.timeIntervalSince1970)
        (c.stepFree, c.lessOutside, c.maxWalkMin, c.origin) = (
            settings.effective.stepFree,
            settings.lessOutside,
            settings.maxWalkMin,
            from.title
        )

        let isWalk = found.best.id == found.walk?.id,
            best = found.list.firstIndex { $0.id == found.best.id }.map { $0 + 1 }
        let open = f.open ?? (isWalk ? .text("walk") : .number(best ?? 0))
        let one: JourneyTimeline? = if case .number(let n) = open,
                                       list.indices.contains(n - 1) { list[n - 1] }
        else { open == .text("walk") ? walk : nil }
        guard let one, isWalk || best != nil else { throw Wrong("there is no trip \(open) to open") }
        return .some([
            "trips": .list(JourneyListModel.rows(list, c).rows.map(row)), "onFoot": walk.map { card($0, c) },
            "first": isWalk ? .text("on foot") : .number(best!), "opened": opened(one, open, c),
        ])
    }

    /// The card of the way on foot (`JourneysScreen.walkCard`).
    private func card(_ t: JourneyTimeline, _ c: SheetContext) -> Plain {
        let head = t.head(c), times = head.times.components(separatedBy: " – ")
        return .some([
            "day": .words(head.day),
            "leaves": .text(times[0]),
            "arrives": .text(times[1]),
            "lasts": .text(SwissTime.shortDuration(from: t.start, to: t.end)),
            "far": .text(JourneyTimeline.distance(Double(t.walkMetres(0) ?? Int(t.journey.api.walkM))))
        ])
    }

    /// A row of the list (`JourneyRow`).
    private func row(_ r: JourneyRowModel) -> Plain {
        let chain = r.chain.items.map { item -> String in
            switch item {
            case .walk(let minutes, let over): "walk \(minutes)\(over ? " (too long)" : "")"
            case .ride(let line): line.label
            case .via(let name, _): "via \(name)"
            }
        }
        return .some([
            "day": .words(r.day), "says": .words(r.cancelled ? r.title : r.state), "leaves": .text(r.leave),
            "arrives": .text(r.arrive), "lasts": .text(r.duration), "changes": .text(r.changes),
            "chain": .list(chain.map(Plain.text)), "boards": .words(r.boards),
            "platform": .words(r.board?.platform.title), "sectors": .words(r.board?.platform.sectors),
            "was": .words(r.board?.platform.planned), "late": .late(r.board?.late),
            "trouble": .words(r.skipped), "flag": .words(r.flagText), "alert": .words(r.alert?.text),
            "translated": r.isAlertTranslated ? .flag(true) : nil,
            // (none of the examples has these: once one does, all apps are to say it)
            "outside": .words(r.outside), "crowd": r.crowd.map { .text(Crowding.text($0)) },
            "more": r.chain.more > 0 ? .number(r.chain.more) : nil,
        ])
    }

    /// The trip opened (`JourneyHeader`, `JourneyStepsView`).
    private func opened(_ t: JourneyTimeline, _ which: Plain, _ c: SheetContext) -> Plain {
        let head = t.head(c), times = head.times.components(separatedBy: " – "),
            summary = head.summary.components(separatedBy: " · "), ended = t.hasEnded(
                now: c.now,
                c.span
            )
        let first = ended ? FirstAction(text: "This journey has ended", state: .plain, late: 0) : t.firstAction(c)
        return .some([
            "trip": which, "day": .words(head.day), "leaves": .text(times[0]), "arrives": .text(times[1]),
            "lasts": .text(summary[0]), "changes": .text(summary.dropFirst().joined(separator: " · ")),
            "says": .words([first.text, first.stop, first.late == 0 ? nil : SwissTime.delay(first.late)]
                .compactMap { $0 }.joined(separator: " ")),
            "platform": .words(first.platform?.title), "sectors": .words(first.platform?.sectors),
            "was": .words(first.platform?.planned), "alerts": .list(t.notices().map { .text(note($0)) }),
            "steps": .list(t.items(c).map(step)),
        ])
    }
    private func note(_ n: StepNote) -> String {
        [n.text, n.line?.label, n.name, n.time].compactMap { $0 }
            .joined(separator: " ")
    }
    private func spare(_ s: SpareLine) -> String {
        s.text + (s.note.map { " — \($0)" } ?? "")
    }

    private func step(_ item: SheetItem) -> Plain {
        switch item {
        case .place(let p): return .some(["place": .text(p.name), "time": .text(p.clock), "note": .words(p.note)])
        case .walk(let w):
            let easy = w.meta.first { $0.contains(" to spare") },
                far = w.meta.first { $0.wholeMatch(of: #/[\d.]+ k?m/#) != nil }, spares = [
                    w.spare,
                    w.onward,
                    w.overMaximum
                ].compactMap { $0 }.map(spare)
            return .some([
                w.isChange ? "change" : "walk": .text(w.samePlatform ? w.lead : "to \(w.target)"),
                "lead": w.samePlatform || w.lead == (w.isChange ? "Change to" : "Walk to") ? nil : .text(w.lead),
                "lasts": .words(w.duration), "far": .words(far),
                "way": .list((w.meta.filter { $0 != easy && $0 != far }
                        .flatMap { $0.components(separatedBy: ", ") } + (w.stepFree ? ["Step-free"] : []))
                    .map(Plain.text)),
                "spare": .words(([easy].compactMap { $0 } + spares).joined(separator: " / ")),
                "notes": .list(w.notes.map { .text(note($0)) }),
            ])
        case .ladder(let l):
            let rows = l.rows.map { row -> String in
                switch row {
                case .fold(_, let text): return text
                case .passed(let name, let note): return "\(name) · \(note)"
                case .stop(let s):
                    return [
                        s.clock,
                        s.name,
                        s.via,
                        s.walk.map { "\($0) on foot" },
                        s.next + (s.board.map { " from \($0)" } ?? ""),
                        s.planned ? "Planned" : nil,
                        s.spare
                    ].compactMap { $0 }.joined(separator: " · ")
                }
            }
            return .some([
                "change": .text("to \(l.to.label)"),
                "to": .text(l.headsign),
                "at": .list(rows.map(Plain.text)),
                "way": .list((l.features + (l.stepFree ? ["Step-free"] : [])).map(Plain.text)),
                "spare": .words(l.warning.map(spare)),
                "notes": .list(l.notes.map { .text(note($0)) }),
                "tail": .text("\(l.tail) \(l.tailName)")
            ])
        case .ride(let r):
            var board: Plain?
            switch r.board {
            case .ladder: break
            case .aboard(let since): board = .text(["since \(since)", r.boardVia].compactMap { $0 }
                    .joined(separator: " · "))
            case .stop(let time, let name, let platform): board = stop(time, name, r.boardVia, platform)
            }
            let turns = r.parts.dropFirst().map { p -> Plain in
                let t = p.turn,
                    time = t?.time.map { "\($0.clock)\($0.delay.map { " \($0)" } ?? "") Stay on board" } ?? "Stay on board"
                return .text([
                    time,
                    t.map { "\($0.text) \($0.stop)" },
                    t?.via,
                    "\(p.line.label) to \(p.headsign)",
                    p.summary
                ].compactMap { $0 }.joined(separator: " · "))
            }
            return .some([
                "ride": .text(r.line.label),
                "to": .text(r.headsign),
                "board": board,
                "stops": .words(r.parts.first?.summary),
                "leave": r.alight.map { stop($0.time, $0.name, r.alightVia, $0.platform) },
                "trouble": .words(r.trouble),
                "timetableOnly": r.timetableOnly ? .flag(true) : nil,
                "turns": .list(Array(turns)),
                "notes": .list(([r.split].compactMap { $0 } + r.notes).map { .text(note($0)) })
            ])
        }
    }
    private func stop(_ time: SheetTime?, _ name: String, _ via: String?, _ platform: QuayInfo) -> Plain {
        .some([
            "time": .words(time?.clock),
            "late": .late(time?.late),
            "stop": .text(name),
            "via": .words(via),
            "platform": .words(platform.title),
            "was": .words(platform.planned)
        ])
    }

    // MARK: Comparing

    /// "trips.0.late: 3 | nothing", for each place where the two differ.
    private static func differences(_ must: Plain?, _ shows: Plain?, _ at: String = "") -> [String] {
        func below(_ key: String) -> String {
            at.isEmpty ? key : "\(at).\(key)"
        }
        switch (must, shows) {
        case (.map(let a)?, .map(let b)?): return Set(a.keys).union(b.keys).sorted().flatMap { differences(
                a[$0],
                b[$0],
                below($0)
            ) }
        case (.list(let a)?, .list(let b)?):
            return (0 ..< max(a.count, b.count)).flatMap { n in differences(
                n < a.count ? a[n] : nil,
                n < b.count ? b[n] : nil,
                below("\(n)")
            ) }
        default: return must == shows ? [] :
            ["\(at): \(must?.description ?? "nothing") | \(shows?.description ?? "nothing")"]
        }
    }
}

private extension String { var keys: ArraySlice<String> { split(separator: ".").map(String.init)[...] } }

/// What is shown, as the files have it.
nonisolated private enum Plain: Decodable, Equatable, CustomStringConvertible {
    case null, flag(Bool), number(Int), text(String), list([Plain]), map([String: Plain])

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let v = try? c.decode(Bool.self) { self = .flag(v) }
        else if let v = try? c.decode(Int.self) { self = .number(v) }
        else if let v = try? c.decode(String.self) { self = .text(v) }
        else if let v = try? c.decode([Plain].self) { self = .list(v) }
        else { self = .map(try c.decode([String: Plain].self)) }
    }
    /// Only what there is: nothing empty is written down.
    static func some(_ all: [String: Plain?]) -> Plain {
        .map(all.compactMapValues { $0 == .list([]) ? nil : $0 })
    }
    static func words(_ s: String?) -> Plain? {
        s.flatMap { $0.isEmpty ? nil : .text($0) }
    }
    /// (as it is written: "+3 min", "−1 min")
    static func late(_ m: Int?) -> Plain? {
        m.flatMap { m in
            m == 0 ? nil : SwissTime
                .delay(m) == "\(m > 0 ? "+" : "−")\(abs(m)) min" ? .number(m) : .text(SwissTime.delay(m))
        }
    }

    var description: String {
        switch self {
        case .null: "null"
        case .flag(let v): "\(v)"
        case .number(let v): "\(v)"
        case .text(let v): v
        case .list(let v): "[\(v.map(\.description).joined(separator: ", "))]"
        case .map(let v): "{\(v.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" }.joined(separator: ", "))}"
        }
    }

    /// Puts what `to` makes of what is there wherever the keys lead ("*": all of a list); nil takes it away. False where they lead nowhere.
    /// - Parameter missing: also where nothing is there yet
    @discardableResult
    mutating func change(_ keys: ArraySlice<String>, missing: Bool = true, _ to: (Plain?) -> Plain?) -> Bool {
        guard let key = keys.first else { return false }
        let rest = keys.dropFirst()
        switch self {
        case .map(var m):
            if rest.isEmpty {
                guard missing || m[key] != nil else { return false }
                m[key] = to(m[key])
            } else {
                guard var below = m[key], below.change(rest, missing: missing, to) else { return false }
                m[key] = below
            }
            self = .map(m)
        case .list(let l):
            guard key == "*" || Int(key).map(l.indices.contains) == true else { return false }
            var any = false
            self = .list(l.enumerated().compactMap { n, was in
                guard key == "*" || key == "\(n)" else { return was }
                if rest.isEmpty { any = true; return to(was) }
                var below = was
                if below.change(rest, missing: missing, to) { any = true }
                return below
            })
            return any
        default: return false
        }
        return true
    }
}
