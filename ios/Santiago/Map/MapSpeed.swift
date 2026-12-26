#if DEBUG
import CoreLocation
import MapLibre
import OSLog
import UIKit

/// What MapLibre did with its tiles, and when (`MapHost` hears of it from whichever thread works on them).
nonisolated enum TileLog {
    struct Entry: Sendable { var what: Int, source: String, time: Double }
    static let now = OSAllocatedUnfairLock(initialState: [Entry]())

    static func add(_ what: MLNTileOperation, _ source: String) {
        let e = Entry(what: what.rawValue, source: source, time: CACurrentMediaTime())
        now.withLock { $0.append(e) }
    }
    static func take() -> [Entry] { now.withLock { list in defer { list = [] }; return list } }
}

nonisolated extension [TileLog.Entry] {
    func of(_ what: MLNTileOperation...) -> [TileLog.Entry] { filter { e in what.contains { $0.rawValue == e.what } } }
    var text: String {
        "asked \(of(.requestedFromCache, .requestedFromNetwork).count) loaded \(of(.loadFromCache, .loadFromNetwork).count) parsed \(of(.endParse).count) cancelled \(of(.cancelled).count)"
    }
}

/// How long the ground takes to come (docs/map.md, "How fast the ground is there"): a map of its own over the app's, made anew for each round, with nothing
/// of the app's layers on it. What counts is what is seen: a small picture of the map every few frames, held against the last one of the leg.
/// `useful` is when 60 % of what had to come is as it stays, `full` when 97 % is. All in milliseconds from the moment the camera was sent. Only what the ground's own colour
/// does not show counts: else a map that is empty would be right wherever the land is pale.
final class MapSpeed: NSObject {
    private struct Leg { var name: String, useful, full, answer, parsed: Double?; var network = 0, cache = 0, parses = 0, counted = 0 }
    private typealias Look = (time: Double, pixels: [UInt8])

    private static let wide = 50, high = 108
    private let screen: UIView, app: MapModel, style: MapStyleChoice
    private var legs: [Leg] = []

    init(over app: MapModel, style: MapStyleChoice) {
        (self.app, self.style) = (app, style)
        screen = app.hostView().view
    }

    /// Each round has another town, so that no round finds the tiles of the one before; none where the simulator stands (Bern), as the map round there is kept (`MapKeep`).
    private static let places = [(47.4995, 8.7240), (47.3769, 8.5417), (47.5596, 7.5886), (46.5197, 6.6323), (47.0502, 8.3093), (47.4245, 9.3767)]

    /// - Parameter rounds: with an empty cache and then again with what that has kept, each
    func run(rounds: Int) async {
        app.isAway = true
        for (lat, lon) in Self.places.prefix(rounds) {
            let c = CLLocationCoordinate2D(latitude: lat, longitude: lon)
            await Self.forget()
            for kind in ["cold", "warm"] { await round(c, kind) }
        }
        app.isAway = false
        MapMeter.show(report, on: app)
    }

    /// Nothing of the map is on the phone any more.
    private static func forget() async {
        await withCheckedContinuation { (go: CheckedContinuation<Void, Never>) in MLNOfflineStorage.shared.clearAmbientCache { _ in go.resume() } }
        URLCache.shared.removeAllCachedResponses()
        try? FileManager.default.removeItem(at: FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appending(path: "World"))
    }

    private func round(_ c: CLLocationCoordinate2D, _ kind: String) async {
        let defaults = UserDefaults(suiteName: "map-speed")!
        defaults.removePersistentDomain(forName: "map-speed")
        let model = MapModel(defaults: defaults)
        model.style = style
        model.setCamera(center: c, zoom: 15, duration: 0)
        await leg("\(kind) start", most: 9) {
            let v = model.hostView().view
            v.frame = self.screen.bounds
            self.screen.superview?.insertSubview(v, aboveSubview: self.screen)
        } of: { model.hostView() }
        func to(_ name: String, east: Double = 0, north: Double = 0, _ zoom: Double, over: Double = 0) async {
            await leg("\(kind) \(name)", most: 6) {
                model.setCamera(center: LiveGeo.offset(c, east: east, north: north), zoom: zoom, duration: over)
            } of: { model.hostView() }
        }
        await to("pan", east: 6000, 15)
        await to("fling", east: 7600, north: 1200, 15, over: 0.8)
        await to("out 4", 11)
        await to("in 5", 16)
        model.hostView().view.removeFromSuperview()
        model.hostView().close()
    }

    /// Nothing is on its way any more, to the flat map or to the world.
    private static func isIdle(_ host: MapHost) -> Bool {
        let log = TileLog.now.withLock { $0 }, open = log.of(.requestedFromNetwork).count - log.of(.loadFromNetwork, .error, .cancelled).count
        return open <= 0 && (host.world as? WorldMap)?.renderer.context.feed.isBusy != true
    }

    /// - Parameter most: seconds; it is over sooner, when nothing has come and nothing has changed for a second
    private func leg(_ name: String, most: Double, _ go: () -> Void, of host: () -> MapHost) async {
        _ = TileLog.take()
        // (what was there before; a new map begins with nothing)
        let bare = Self.colour(MapStyle(host().theme).ground), before = name.hasSuffix("start") ? bare : Self.look(host().view)
        let began = CACurrentMediaTime()
        go()
        var looks: [Look] = [], quiet = began
        while case let now = CACurrentMediaTime(), now - began < most, now - began < 1.5 || now - quiet < 1 {
            try? await Task.sleep(for: .milliseconds(40))
            guard let p = Self.look(host().view) else { continue }
            if !Self.isIdle(host()) || looks.last.map({ was in (0..<Self.wide * Self.high).contains { !Self.same(was.pixels, p, $0) } }) ?? true { quiet = CACurrentMediaTime() }
            looks.append((CACurrentMediaTime() - began, p))
        }
        guard let last = looks.last?.pixels, let first = before else { return }
        let counts = (0..<Self.wide * Self.high).filter { !Self.same(first, last, $0) && !Self.same(last, bare, $0) }
        func share(_ p: [UInt8]) -> Double { counts.isEmpty ? 1 : Double(counts.count { Self.same(p, last, $0) }) / Double(counts.count) }
        // (as it stays: the last moment it was less)
        func since(_ least: Double) -> Double? {
            guard let k = looks.lastIndex(where: { share($0.pixels) < least }) else { return looks.first?.time }
            return k + 1 < looks.count ? looks[k + 1].time : nil
        }
        let log = TileLog.take(), net = log.of(.loadFromNetwork), kept = log.of(.loadFromCache), parses = log.of(.endParse)
        let l = Leg(name: name, useful: since(0.6), full: since(0.97), answer: (net + kept).map(\.time).max().map { $0 - began }, parsed: parses.map(\.time).max().map { $0 - began },
                    network: net.count, cache: kept.count, parses: parses.count, counted: counts.count)
        legs.append(l)
        Logger(subsystem: "app.omniroute.santiago", category: "Meter").notice("\(Self.line(name, [l]), privacy: .public)")
    }

    private static func same(_ a: [UInt8], _ b: [UInt8], _ k: Int) -> Bool {
        (0..<3).allSatisfy { abs(Int(a[4 * k + $0]) - Int(b[4 * k + $0])) <= 9 }
    }

    /// A picture of nothing but this.
    private static func colour(_ c: UIColor) -> [UInt8] {
        var (r, g, b, a) = (CGFloat(0), CGFloat(0), CGFloat(0), CGFloat(0))
        c.getRed(&r, green: &g, blue: &b, alpha: &a)
        return [[UInt8]](repeating: [r, g, b, a].map { UInt8(($0 * 255).rounded()) }, count: wide * high).flatMap(\.self)
    }

    /// The map as it is on the screen, small.
    private static func look(_ v: UIView) -> [UInt8]? {
        guard v.bounds.height > 0 else { return nil }
        var pixels = [UInt8](repeating: 0, count: wide * high * 4)
        return pixels.withUnsafeMutableBytes { b in
            guard let g = CGContext(data: b.baseAddress, width: wide, height: high, bitsPerComponent: 8, bytesPerRow: 4 * wide, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            UIGraphicsPushContext(g)
            defer { UIGraphicsPopContext() }
            return v.drawHierarchy(in: CGRect(x: 0, y: 0, width: wide, height: high), afterScreenUpdates: false)
        } ? pixels : nil
    }

    private var report: String {
        var names: [String] = []
        for l in legs where !names.contains(l.name) { names.append(l.name) }
        return "MAP SPEED ms, medians: useful / full (answers, parsed; network + cache, parses; points that count)\n" + names.map { n in Self.line(n, legs.filter { $0.name == n }) }.joined(separator: "\n")
    }

    private static func line(_ name: String, _ legs: [Leg]) -> String {
        func middle(_ v: [Double?]) -> String { // (one that never came counts as the slowest)
            let s = v.map { $0 ?? .infinity }.sorted(), m = s[s.count / 2]
            return m.isFinite ? "\(Int(m * 1000))" : "–"
        }
        func count(_ v: [Int]) -> Int { v.sorted()[v.count / 2] }
        return "\(name): \(middle(legs.map(\.useful))) / \(middle(legs.map(\.full))) (\(middle(legs.map(\.answer))), \(middle(legs.map(\.parsed))); \(count(legs.map(\.network))) + \(count(legs.map(\.cache))), \(count(legs.map(\.parses))); \(count(legs.map(\.counted))))"
    }
}
#endif
