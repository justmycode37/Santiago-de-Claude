import Foundation
import Observation

/// Which lifts are open, asked of LiftRadar only while "Lift busyness" is on (apps/web/src/extensions/ski/index.ts `liftStatus`), or about the one area
/// whose lifts were asked for in Ski day. Else no request leaves the phone; switched off, what was known is forgotten.
@Observable
final class LiftStates {
    /// "Lift busyness", kept.
    var isOn: Bool {
        didSet {
            guard isOn != oldValue else { return }
            defaults.set(isOn, forKey: Self.key)
            if !isOn { forget() }
        }
    }
    /// What is known, by area.
    private(set) var known: [String: LiftRadar.Status] = [:]
    /// The areas an answer came for, also one that says nothing.
    private(set) var answered: Set<String> = []
    /// The areas asked for by a tap in Ski day, until the app is ended or "Lift busyness" is switched off. Nothing else shows their states.
    private(set) var allowed: Set<String> = []

    static let key = "santiago.ski.busy"
    /// How long a way waits for the states (s).
    static let patience = 3.0

    private struct Asked { var until: Date, task: Task<LiftRadar.Status?, Never> }
    @ObservationIgnored private var asked: [String: Asked] = [:]
    @ObservationIgnored private var index: (until: Date, task: Task<[LiftRadar.Resort]?, Never>)?
    private let defaults: UserDefaults
    private let now: () -> Date
    private let fetch: ServiceCall<URL>

    init(
        defaults: UserDefaults = .standard,
        now: @escaping () -> Date = { AppClock.now },
        fetch: @escaping @Sendable (URL) async throws -> Data = LiftStates.ask
    ) {
        self.defaults = defaults
        self.now = now
        self.fetch = ServiceCall(ask: fetch)
        isOn = defaults.bool(forKey: Self.key)
    }

    nonisolated static func ask(_ url: URL) async throws -> Data {
        guard LiftRadar.isOwn(url) else { throw URLError(.badURL) }
        let (data, response) = try await URLSession.shared.data(for: URLRequest(url: url, timeoutInterval: 8))
        guard response.isOK, data.count <= SportParsing.maxBytes else { throw URLError(.badServerResponse) }
        return data
    }

    func forget() {
        asked.values.forEach { $0.task.cancel() }
        index?.task.cancel()
        (asked, known, answered, allowed, index) = ([:], [:], [], [], nil)
    }

    /// "Check which lifts are open", in Ski day.
    func allow(_ area: String) {
        if !mayAsk(area) { allowed.insert(area) }
    }
    func mayAsk(_ area: String) -> Bool {
        isOn || allowed.contains(area)
    }

    /// The states of an area's lifts, asked for once an hour; nil: none is known.
    @discardableResult
    func status(of area: SportArea) async -> LiftRadar.Status? {
        guard mayAsk(area.id) else { return nil }
        if let a = asked[area.id], now() < a.until { return await a.task.value }
        let resorts = resorts(), fetch = fetch, at = now()
        let task = Task { [weak self] () -> LiftRadar.Status? in
            guard let all = await resorts.value else {
                // (switched off meanwhile, perhaps on again: that is no answer)
                if !Task.isCancelled { self?.keep(area.id, until: LiftRadar.keepUntil(at, nil), nil) }
                return nil
            }
            let read = await Self.reports(LiftRadar.resorts(of: area.id, area.box, in: all), fetch: fetch)
            guard let self, !Task.isCancelled, mayAsk(area.id) else { return nil }
            let now = now(), status = LiftRadar.status(area.lifts, read.reports, now: now)
            let fresh = read.reports.map(\.updated).filter { LiftRadar.isFresh($0, now: now) }
            keep(
                area.id,
                until: min(LiftRadar.keepUntil(now, fresh),
                           read.failed ? LiftRadar.keepUntil(now, nil) : .distantFuture),
                status
            )
            return status
        }
        asked[area.id] = Asked(until: .distantFuture, task: task)
        return await task.value
    }

    private func keep(_ area: String, until: Date, _ status: LiftRadar.Status?) {
        guard mayAsk(area) else { return }
        asked[area]?.until = until
        if !answered.contains(area) { answered.insert(area) }
        if known[area] != status { known[area] = status }
    }

    /// The states of these areas, or what is known after three seconds.
    func ready(_ areas: [SportArea]) async {
        if isOn { await wait(for: areas) }
    }
    /// The same for Ski day.
    func dayReady(_ area: SportArea) async {
        if mayAsk(area.id) { await wait(for: [area]) }
    }

    private func wait(for areas: [SportArea]) async {
        guard !areas.isEmpty else { return }
        let (done, end) = AsyncStream.makeStream(of: Void.self)
        let asks = areas.map { a in Task { _ = await status(of: a) } }
        Task {
            for ask in asks { await ask.value }
            end.finish()
        }
        let timer = Task {
            try? await Task.sleep(for: .seconds(Self.patience))
            end.finish()
        }
        for await _ in done {}
        timer.cancel()
    }

    private func resorts() -> Task<[LiftRadar.Resort]?, Never> {
        if let index, now() < index.until { return index.task }
        let fetch = fetch
        let task = Task { [weak self] () -> [LiftRadar.Resort]? in
            let all = await Self.index(fetch)
            if let self, !Task.isCancelled { index?.until = now() + (all == nil ? LiftRadar.retry : LiftRadar.keep) }
            return all
        }
        index = (.distantFuture, task)
        return task
    }

    @concurrent
    private static func index(_ fetch: ServiceCall<URL>) async -> [LiftRadar.Resort]? {
        (try? await fetch(LiftRadar.home.appending(path: "json/index.json"))).flatMap { try? LiftRadar.resorts($0) }
    }

    /// Each resort's page, and the report it links to.
    @concurrent
    private static func reports(_ resorts: [LiftRadar.Resort],
                                fetch: ServiceCall<URL>) async -> (reports: [LiftRadar.Report], failed: Bool)
    {
        await withTaskGroup(of: (Int, Result<LiftRadar.Report?, any Error>).self) { group in
            for (i, r) in resorts.enumerated() {
                group.addTask {
                    do {
                        guard let details = try LiftRadar.details(await fetch(LiftRadar.url(r))) else { return (
                            i,
                            .success(nil)
                        ) }
                        return (i, .success(try LiftRadar.report(await fetch(details))))
                    } catch { return (i, .failure(error)) }
                }
            }
            // (in the resorts' order, not in that of the answers)
            var reports = [LiftRadar.Report?](repeating: nil, count: resorts.count), failed = false
            for await (i, r) in group {
                switch r {
                case .success(let report): reports[i] = report
                case .failure: failed = true
                }
            }
            return (reports.compactMap(\.self), failed)
        }
    }

    // MARK: What it says

    /// Not older than twelve hours.
    private func fresh(_ area: String) -> LiftRadar.Status? {
        known[area].flatMap { LiftRadar.isFresh(
            $0.updated,
            now: now()
        ) ? $0 : nil }
    }

    func isClosed(_ area: String,
                  _ lift: Int) -> Bool
    {
        isOn && fresh(area)
            .map { $0.open.indices.contains(lift) && $0.open[lift] == false } == true
    }

    /// The lifts of the bike map's area that are closed on the ski map, of whose areas alone it is known. Both maps have a lift from the same line of
    /// OpenStreetMap: it is the one that goes the same way point by point (its number is another there, and at times its area).
    func closed(in bikes: SportArea, asOf ski: some Sequence<SportArea>) -> Set<Int> {
        guard isOn else { return [] }
        let ways = Set(ski.lazy.filter { $0.box.intersects(bikes.box) }.flatMap { a in
            a.lifts.indices.filter { self.isClosed(
                a.id,
                $0
            ) }.map { a.lifts[$0].path }
        })
        return Set(bikes.lifts.indices.filter { ways.contains(bikes.lifts[$0].path) })
    }

    /// "12 of 20 reported lifts open", of those whose state is known, and where that is from; nil: nothing is known.
    func summary(_ area: SportArea) -> (text: String, source: String)? {
        guard isOn, let s = fresh(area.id) else { return nil }
        let states = SportLiftRow.rows(area, .ski)
            .compactMap { s.open.indices.contains($0.index) ? s.open[$0.index] : nil }
        guard !states.isEmpty else { return nil }
        return (
            String(localized: "\(states.count(where: \.self)) of \(states.count) reported lifts open"),
            LiftRadar.credit(s.time(s.updated), now: now())
        )
    }

    /// How many are open; nil: nothing is known.
    func openCount(_ area: SportArea) -> Int? {
        guard isOn, let s = fresh(area.id) else { return nil }
        let states = SportLiftRow.rows(area, .ski)
            .compactMap { s.open.indices.contains($0.index) ? s.open[$0.index] : nil }
        return states.isEmpty ? nil : states.count(where: \.self)
    }

    /// For Ski day, which looks at when each lift was reported.
    func dayStatus(_ area: String) -> LiftRadar.Status? {
        mayAsk(area) ? fresh(area) : nil
    }

    /// Whether a lift is open; nil: not known.
    func isOpen(_ area: String,
                _ lift: Int) -> Bool?
    {
        isOn ? fresh(area)
            .flatMap { $0.open.indices.contains(lift) ? $0.open[lift] : nil } : nil
    }

    /// The waits a way counts; nil while it is off.
    func waits(_ area: SportArea) -> [Double]? {
        isOn ? LiftRadar.waits(area.lifts, fresh(area.id), at: now()) : nil
    }

    /// "Open · about 6 min wait (estimate)", and where that is from; nil while it is off.
    func line(_ area: SportArea, _ lift: Int) -> (text: String, source: String?)? {
        guard isOn, area.lifts.indices.contains(lift) else { return nil }
        let s = fresh(area.id)
        return LiftRadar.line(
            area.lifts[lift],
            open: s.flatMap { $0.open.indices.contains(lift) ? $0.open[lift] : nil },
            updated: s?.time(ofLift: lift),
            now: now()
        )
    }
    /// While a lift's state is on its way.
    static var checking: String { String(localized: "Checking whether it is open…") }
}
