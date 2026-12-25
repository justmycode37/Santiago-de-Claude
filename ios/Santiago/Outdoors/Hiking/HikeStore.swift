import CoreLocation
import Foundation
import Observation

/// The hikes: swisstopo's signed routes, looked for in view or by name, and those you import from GPX files, kept on this device
/// (src/extensions/hiking/index.ts).
@Observable
final class HikeStore {
    // MARK: The list

    /// Yours, the newest first.
    private(set) var mine: [Hike] = []
    /// What is typed in the list's search field.
    var query = "" { didSet { if query != oldValue { look(after: .milliseconds(300)) } } }
    /// The signed routes in view, or by that name.
    private(set) var found: [HikeRow] = []
    private(set) var isLooking = false
    /// Why there are none.
    private(set) var emptyNote: String?
    /// swisstopo did not answer: it may be asked again.
    private(set) var isUnreachable = false
    /// By name, not those in view.
    var isSearch: Bool { !trimmed.isEmpty }
    /// All signed routes as lines on the map, while the list is open.
    var showsNetwork: Bool { didSet { if showsNetwork != oldValue { defaults.set(!showsNetwork, forKey: Self.hiddenKey) } } }
    private static let hiddenKey = "santiago.hiking.networkHidden"
    /// Yours that match what is typed.
    var yours: [Hike] {
        trimmed.isEmpty ? mine : mine.filter { "\($0.name) \($0.stretch)".localizedCaseInsensitiveContains(trimmed) }
    }

    // MARK: One hike

    /// The hike on its page and on the map.
    private(set) var shown: Hike?
    private(set) var isLoading = false
    /// The signed route that could not be loaded.
    private(set) var failed: String?
    enum Heights: Equatable { case loading, none, known(HikeProfile) }
    private(set) var heights = Heights.loading
    var profile: HikeProfile? { if case .known(let p) = heights { return p } else { return nil } }
    var climb: (up: Int, down: Int)? { profile?.climb }
    /// The walking time; nil while the heights are on their way.
    var minutes: Int? {
        guard let shown, heights != .loading else { return nil }
        let c = climb ?? (0, 0)
        return Hike.minutes(km: shown.km, up: c.up, down: c.down)
    }

    /// The point of the profile under the finger, shown on the map.
    var touched: HikeProfile.Sample? { didSet { if (touched != nil) != isTouched { isTouched.toggle() } } }
    private(set) var isTouched = false

    // MARK: While you walk it

    /// How far you are along the hike shown; nil while you are not on its trail.
    private(set) var underway: HikeNow?
    /// You are where the hike shown is: the position is wanted as exactly as it goes (`Outdoors.locationNeeds`).
    private(set) var isAround = false
    /// The app may know exactly where you are (`know`).
    @ObservationIgnored private var mayKnow = true
    /// The trail of the hike shown and the walk along it so far. Only in memory; kept when the page is closed, for when it is opened again.
    @ObservationIgnored private var trek: (hike: Hike, line: HikeLine, walk: HikeWalk?)?
    /// The walking speed of Settings, and the time.
    @ObservationIgnored var walkKmh: () -> Double = { Settings().walkKmh }
    @ObservationIgnored var now: () -> Date = { AppClock.now }
    /// The fixes of the last minutes: with them a hike that is opened on its trail says at once how far you are.
    @ObservationIgnored var recentFixes: () -> [LiveFix] = { [] }

    /// What went wrong, to say once; the screen clears it.
    var message: String?
    /// A file opened from another app while the add-on is off: read once it is on.
    private(set) var waiting: URL?
    /// Counts the hikes the map should fit.
    private(set) var fit = 0

    @ObservationIgnored private(set) var isListOpen = false
    @ObservationIgnored private var view: (box: SportBox, zoom: Double, width: Int, height: Int)?
    @ObservationIgnored private var looking: Task<Void, Never>?
    @ObservationIgnored private var opening: Task<Void, Never>?
    @ObservationIgnored private var measuring: Task<Void, Never>?
    @ObservationIgnored private var unsaved: Set<String> = []
    /// Yours could not be read: nothing is written over them.
    @ObservationIgnored private var isUnread = false
    private let file: URL
    private let defaults: UserDefaults
    /// Where the system puts copies of files other apps hand over.
    private let inbox: URL
    private let fetch: ServiceCall<URLRequest>

    private var trimmed: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// - Parameters:
    ///   - inbox: nil: the app's own, which is tidied only where the hikes are the app's own too
    ///   - start: when the app starts, by the phone's clock as the files' dates are
    init(folder: URL = OutdoorFiles.folder, inbox: URL? = nil, start: Date = Date(), defaults: UserDefaults = .standard,
         fetch: @escaping @Sendable (URLRequest) async throws -> Data = HikeStore.ask) {
        self.defaults = defaults
        showsNetwork = !defaults.bool(forKey: Self.hiddenKey)
        file = folder.appendingPathComponent("hikes.json")
        self.inbox = inbox ?? Self.appInbox
        self.fetch = ServiceCall(ask: fetch)
        readMine()
        if folder == OutdoorFiles.folder { _ = Self.tidied } else { Self.tidy(folder, inbox: inbox, now: start) }
    }

    private nonisolated static var appInbox: URL { .documentsDirectory.appending(path: "Inbox") }
    /// The app's own folders, once as it starts: this store is made anew whenever its view is, and by then a file may wait to be read, or be with the
    /// share sheet.
    private nonisolated static let tidied: Void = {
        #if os(iOS) // (on a Mac only the tests run, and these would be the folders of whoever runs them)
        tidy(OutdoorFiles.folder, inbox: appInbox, now: Date())
        dropExports()
        #endif
    }()

    /// What nobody comes back for. A file that waited for the add-on is known only until the app ends; a list that was set aside is there for a
    /// month, for a version that can read it.
    private nonisolated static func tidy(_ folder: URL, inbox: URL?, now: Date) {
        if let inbox { remove(in: inbox, after: 86_400, now: now) }
        remove(in: folder, named: asideName, after: 30 * 86_400, now: now)
    }
    private nonisolated static let asideName = "hikes-damaged-"

    /// Removes the hikes written as GPX files for the share sheet (`GpxDocument`), each in a folder of its own.
    nonisolated static func dropExports(in tmp: URL = FileManager.default.temporaryDirectory) {
        for old in (try? FileManager.default.contentsOfDirectory(at: tmp, includingPropertiesForKeys: nil)) ?? [] where old.lastPathComponent.hasPrefix("gpx-") { try? FileManager.default.removeItem(at: old) }
    }

    /// Removes the files that came into `folder` longer than `s` seconds ago. (Their other dates are those of what they are copies of.)
    private nonisolated static func remove(in folder: URL, named name: String = "", after s: Double, now: Date) {
        let files = FileManager.default, keys: Set<URLResourceKey> = [.isRegularFileKey, .addedToDirectoryDateKey]
        for file in (try? files.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys))) ?? [] where file.lastPathComponent.hasPrefix(name) {
            guard let v = try? file.resourceValues(forKeys: keys), v.isRegularFile == true, let came = v.addedToDirectoryDate, now.timeIntervalSince(came) > s else { continue }
            try? files.removeItem(at: file)
        }
    }

    /// A damaged file is set aside before anything is written, so what is in it is not lost.
    private func readMine() {
        isUnread = false
        guard FileManager.default.fileExists(atPath: file.path) else { return }
        guard let data = try? Data(contentsOf: file) else { isUnread = true; return }
        let (hikes, isWhole) = Hike.list(data)
        if !isWhole {
            let aside = file.deletingLastPathComponent().appendingPathComponent("\(Self.asideName)\(UUID().uuidString.prefix(8)).json")
            do { try FileManager.default.copyItem(at: file, to: aside) } catch { isUnread = true }
        }
        mine += hikes.filter { h in !mine.contains { $0.id == h.id } }
        if !isWhole, !isUnread { _ = save(mine) }
    }

    nonisolated static func ask(_ request: URLRequest) async throws -> Data {
        var request = request
        request.timeoutInterval = 20
        let (data, response) = try await MemoryHTTP.session.data(for: request, upTo: SportParsing.maxBytes)
        guard response.isOK else { throw URLError(.badServerResponse) }
        return data
    }

    // MARK: Looking

    func openList() {
        isListOpen = true
        look()
    }

    func closeList() {
        isListOpen = false
        looking?.cancel()
        isLooking = false
    }

    /// The map settled; `width` and `height`: its size in points.
    func show(_ box: SportBox, zoom: Double, width: Int, height: Int) {
        view = (box, zoom, width, height)
        if isListOpen, trimmed.isEmpty, shown == nil, !isLoading { look() }
    }

    /// Looks again, as after a failure.
    func look(after delay: Duration = .zero) {
        looking?.cancel()
        guard isListOpen, shown == nil else { return }
        let text = trimmed
        looking = Task { [weak self] in
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard let self, !Task.isCancelled else { return }
            guard !text.isEmpty || (view?.zoom ?? 0) >= Wanderland.minZoom else {
                (found, isLooking, isUnreachable, emptyNote) = ([], false, false, String(localized: "Zoom in to see the hiking routes here, or search for one."))
                return
            }
            (isLooking, emptyNote) = (true, nil)
            let rows = await Self.rows(text, view, fetch)
            guard !Task.isCancelled else { return }
            isLooking = false
            isUnreachable = rows == nil
            found = rows ?? []
            emptyNote = rows == nil ? String(localized: "Could not reach swisstopo. Check the connection and try again.")
                : !found.isEmpty ? nil : text.isEmpty ? String(localized: "No signed hiking route here. Move the map, or search for one.") : String(localized: "No hiking route by that name.")
        }
    }

    @concurrent
    private static func rows(_ text: String, _ view: (box: SportBox, zoom: Double, width: Int, height: Int)?, _ fetch: ServiceCall<URLRequest>) async -> [HikeRow]? {
        if !text.isEmpty { return try? await Wanderland.rowsFound(fetch(URLRequest(url: Wanderland.search(text)))) }
        guard let view else { return [] }
        return try? await Wanderland.rowsInView(fetch(URLRequest(url: Wanderland.inView(view.box, width: view.width, height: view.height))))
    }

    // MARK: Opening one

    /// Opens a hike of yours at once, a signed route once it is loaded.
    func open(_ id: String) {
        opening?.cancel()
        (isLoading, failed) = (false, nil)
        if let own = mine.first(where: { $0.id == id }) { return show(own) }
        guard id.hasPrefix("s:") else { return }
        isLoading = true
        opening = Task { [weak self, fetch] in
            let hike = await Self.route(String(id.dropFirst(2)), fetch)
            guard let self, !Task.isCancelled else { return }
            isLoading = false
            if let hike { show(hike) } else { failed = id }
        }
    }

    @concurrent
    private static func route(_ id: String, _ fetch: ServiceCall<URLRequest>) async -> Hike? {
        guard let data = try? await fetch(URLRequest(url: Wanderland.route(id))) else { return nil }
        return try? Wanderland.hike(data, featureID: id)
    }

    private func show(_ hike: Hike) {
        looking?.cancel()
        isLooking = false
        shown = hike
        fit += 1
        measure(hike)
        setOut(on: hike)
    }

    /// Back to the list, and off the map.
    func close() {
        opening?.cancel()
        measuring?.cancel()
        (shown, isLoading, heights, touched, underway, isAround) = (nil, false, .loading, nil, nil, false)
        look()
    }

    private func measure(_ hike: Hike) {
        measuring?.cancel()
        defer { look(at: now()) }
        let own = HikeProfile.own(hike)
        if let own, HikeProfile.isEnough(hike) { heights = .known(own); return }
        heights = .loading
        measuring = Task { [weak self, fetch] in
            let measured = await Self.heights(hike, fetch)
            guard let self, !Task.isCancelled else { return }
            heights = (measured ?? own).map(Heights.known) ?? .none
            look(at: now())
        }
    }

    @concurrent
    private static func heights(_ hike: Hike, _ fetch: ServiceCall<URLRequest>) async -> HikeProfile? {
        guard let data = try? await fetch(Wanderland.heights(hike)), let h = try? Wanderland.heights(data) else { return nil }
        return HikeProfile.measured(h, along: hike)
    }

    /// Walk it the other way; one of yours stays that way.
    func reverse() {
        guard let hike = shown else { return }
        let flipped = hike.reversed
        guard !hike.isYours || change({ $0.map { $0.id == hike.id ? flipped : $0 } }, of: hike.id, failing: String(localized: "Could not save that on this device.")) else { return }
        (shown, touched) = (flipped, nil)
        if let profile { heights = .known(profile.reversed) } else if heights == .loading { measure(flipped) }
        setOut(on: flipped)
    }

    private func setOut(on hike: Hike) {
        if trek?.hike.id != hike.id || trek?.hike.points != hike.points { (trek, isAround) = (HikeLine(hike).map { (hike, $0, nil) }, false) }
        if mayKnow { for fix in recentFixes() { step(fix) } }
        look(at: now())
    }

    /// Whether the app may know exactly where you are. Not any more, the walk is forgotten too, as the position is (`LocationService.forget`).
    func know(_ may: Bool) {
        mayKnow = may
        guard !may else { return }
        trek?.walk = nil
        (underway, isAround) = (nil, false)
    }

    /// Every fix, also those that come with the phone locked while a journey is followed.
    func position(_ fix: LiveFix) {
        guard mayKnow, shown != nil, trek != nil else { return }
        step(fix)
        look(at: now())
    }

    private func step(_ fix: LiveFix) {
        guard let t = trek else { return }
        trek?.walk = HikeWalk.follow(t.line, t.walk, fix)
        let around = t.line.isAround(fix.coordinate)
        if around != isAround { isAround = around }
    }

    /// The time goes on, also where no fix comes: the arrival moves, or it is no longer known where you are. Says whether a fix is missing.
    @discardableResult func look(at time: Date) -> Bool {
        var next: HikeNow?
        if shown != nil, let t = trek, let walk = t.walk { next = .of(t.line, walk, profile: profile, walkKmh: walkKmh(), now: time) }
        if next != underway { underway = next }
        return next == .waiting
    }

    /// "Delete “X” from this device?"
    @discardableResult func delete(_ hike: Hike) -> Bool {
        guard change({ $0.filter { $0.id != hike.id } }, of: hike.id, failing: String(localized: "Could not delete it on this device.")) else { return false }
        if shown?.id == hike.id { close() }
        return true
    }

    /// The start, as a place to go to.
    func start(of hike: Hike) -> AppPlace {
        AppPlace(id: "hike:\(hike.id)", ownName: .start(hike: hike.isYours ? nil : hike.name), coordinate: hike.start.coordinate, kind: .pin, symbol: "figure.hiking")
    }

    private func change(_ new: ([Hike]) -> [Hike], of id: String, failing text: String) -> Bool {
        let list = new(mine)
        guard unsaved.contains(id) || save(list) else { message = text; return false }
        mine = list
        return true
    }

    private func save(_ list: [Hike]) -> Bool {
        guard !isUnread else { return false }
        guard let data = try? JSONEncoder().encode(list.filter { !unsaved.contains($0.id) }) else { return false }
        return OutdoorFiles.write(data, to: file)
    }

    // MARK: GPX files

    /// A file opened from Files, Mail or another app. While the add-on is off it waits.
    func receive(_ url: URL, isOn: Bool) async {
        if isOn { await importFile(url) } else { waiting = url }
    }

    /// The add-on is on: the file that waited is read.
    func readWaiting() async {
        guard let url = waiting else { return }
        waiting = nil
        await importFile(url)
    }

    func forgetWaiting() { waiting = nil }

    /// Reads a GPX file, keeps the hike and opens it.
    func importFile(_ url: URL) async {
        if isUnread { readMine() }
        switch await Self.read(url, inbox: inbox) {
        case .hike(let hike): keep(hike)
        case .failed(let text): message = text
        }
    }

    private enum Reading: Sendable { case hike(Hike), failed(String) }

    @concurrent
    private static func read(_ url: URL, inbox: URL) async -> Reading {
        let mayRead = url.startAccessingSecurityScopedResource()
        defer { if mayRead { url.stopAccessingSecurityScopedResource() } }
        // (a file still in iCloud is fetched first)
        var result = Reading.failed(String(localized: "No track found in that file.")), problem: NSError?
        NSFileCoordinator().coordinate(readingItemAt: url, options: .withoutChanges, error: &problem) { url in
            guard let data = try? firstBytes(of: url, Hike.maxFileBytes + 1) else { return }
            if data.count > Hike.maxFileBytes {
                result = .failed(String(localized: "That file is too big for a hike."))
            } else if let hike = Hike(gpx: data, fileName: url.lastPathComponent, id: UUID().uuidString.lowercased()) {
                result = .hike(hike)
            }
        }
        // (a copy the system made for us can go; any other file is the traveller's own, opened where it is)
        if url.resolvingSymlinksInPath().deletingLastPathComponent().path == inbox.resolvingSymlinksInPath().path { try? FileManager.default.removeItem(at: url) }
        return result
    }

    /// A file's first bytes, at most `max`: its size is not always known, nor always true.
    nonisolated static func firstBytes(of url: URL, _ max: Int) throws -> Data {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var data = Data()
        while data.count < max, let more = try file.read(upToCount: min(max - data.count, 4_000_000)), !more.isEmpty { data += more }
        return data
    }

    private func keep(_ hike: Hike) {
        if !save([hike] + mine) {
            unsaved.insert(hike.id)
            message = String(localized: "Not enough room on this device to keep it: it is here until you close the app.")
        }
        mine.insert(hike, at: 0)
        opening?.cancel()
        isLoading = false
        show(hike)
    }
}
