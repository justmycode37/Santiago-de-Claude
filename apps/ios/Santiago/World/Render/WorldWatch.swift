import Foundation
import QuartzCore

/// Watches the world on this iPhone: keeps its diary (`WorldDiary`), and says so when the phone cannot keep up with it, however little is drawn.
final class WorldWatch {
    /// It is enough: the map goes flat.
    var tooMuch: () -> Void = {}
    private(set) var diary: WorldDiary
    private let defaults: UserDefaults
    private var patience = WorldPatience(), isOpen = false, isNew = true
    private var pace = DiaryPace()
    private var lookedAt = 0.0, askedAt: Double?, idle: Double?
    /// Waits a moment whether the first picture is whole.
    private(set) var settling: Task<Void, Never>?
    private var before = (network: 0, disk: 0)

    init(_ defaults: UserDefaults = .standard) {
        (self.defaults, diary) = (defaults, WorldDiary(build: WorldDiary.app))
        if let last = WorldDiary.last(in: defaults), last.build == diary.build { diary.falls = last.falls }
    }

    /// The world is asked for: from here on the first picture is waited for, and the diary is open. What takes the most memory comes before anything is seen of it.
    func wanted(_ now: Double) {
        guard !isAway, !isBehind else { return }
        if askedAt == nil, diary.loaded == nil { askedAt = now }
        if !isOpen { open(now) }
    }

    /// The app is not in front: from here on it may be ended at any time, by the system or by hand, and that says nothing.
    var isAway = false { didSet { if isAway { close() } } }
    /// Another page is in front of the map: 3D is not on the screen, whatever is made for it (`WorldAhead` keeps an eye on that).
    var isBehind = false { didSet { if isBehind { close() } } }

    /// A frame with the world in it.
    /// - Parameters:
    ///   - interval: seconds since the one before, while the map moves; nil at rest and while the world comes in
    ///   - isWhole: the flat map has given way
    func frame(_ now: Double, interval: Double?, due: Double, budget: Budget, lost: Int, feed: TileFeed,
               isWhole: Bool)
    {
        guard !isAway, !isBehind else { return }
        if !isOpen { open(now) }
        if let interval {
            diary.frame(interval: interval, due: due)
            if patience.frame(interval: interval, due: due, isLeast: budget.isLeast) { tooMuch() }
        }
        (diary.step, diary.lost) = (max(diary.step, budget.step), lost)
        // (the next start begins with it, also after a fall: written at once)
        if diary.room != budget.room {
            diary.room = budget.room
            write(now)
        }
        if let askedAt, isWhole {
            if diary.came == nil { diary.came = now - askedAt }
            wait(now, feed)
        }
        if now - lookedAt > 3 {
            look(now)
            if pace.isDue(now, memory: diary.memory) { write(now) }
        }
    }

    /// The first picture is there once nothing has been on its way for a moment. (A map at rest draws no more frames then.)
    private func wait(_ now: Double, _ feed: TileFeed) {
        guard !feed.isBusy else { (idle, settling) = (nil, nil); return }
        guard idle == nil else { return }
        idle = now
        settling = Task { [weak self, weak feed] in
            try? await Task.sleep(for: .seconds(0.7))
            guard let self, let feed, idle == now, !feed.isBusy, isOpen, let from = askedAt else { return }
            (diary.loaded, askedAt) = (now - from, nil)
            (diary.fetched, diary.kept) = (feed.counts.network, feed.counts.disk)
            save(CACurrentMediaTime())
        }
    }

    private func open(_ now: Double) {
        if isNew { (diary.began, isNew) = (.now, false) }
        (isOpen, diary.isOpen, lookedAt) = (true, true, now)
        pace.begin()
        save(now)
    }

    /// 3D is not on the screen any more: the map is flat, or another page or app is in front of it.
    func close() {
        // (what was not there by then is not waited for: the time would say nothing)
        (askedAt, idle, settling) = (nil, nil, nil)
        guard isOpen else { return }
        isOpen = false
        save(CACurrentMediaTime())
        diary.leave()
        diary.keep(in: defaults)
    }

    /// The system is short of memory.
    func warned() {
        guard isOpen else { return }
        diary.warnings += 1
        save(CACurrentMediaTime())
    }

    /// The iPhone has become warmer, or cooler.
    func heated() {
        guard isOpen else { return }
        save(CACurrentMediaTime())
    }

    private func save(_ now: Double) {
        look(now)
        write(now)
    }
    /// (often, for the most memory and heat there were; written down much less often)
    private func look(_ now: Double) {
        diary.seen += max(0, now - lookedAt)
        lookedAt = now
        diary.memory = max(diary.memory, Self.memory())
        diary.heat = max(diary.heat, ProcessInfo.processInfo.thermalState.rawValue)
    }
    private func write(_ now: Double) {
        diary.keep(in: defaults)
        pace.wrote(now, memory: diary.memory)
    }

    /// Bytes the system counts for the app: what it ends the app for.
    static func memory() -> UInt64 {
        var info = task_vm_info_data_t(),
            count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let ok = withUnsafeMutablePointer(to: &info) { p in
            p.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(
                mach_task_self_,
                task_flavor_t(TASK_VM_INFO),
                $0,
                &count
            ) }
        }
        return ok == KERN_SUCCESS ? info.phys_footprint : 0
    }
}

extension WorldDiary {
    private static let key = "santiago.world.diary"

    /// Version and build of the app that runs.
    nonisolated static let app: String = {
        let i = Bundle.main.infoDictionary ?? [:]
        return "\(i["CFBundleShortVersionString"] as? String ?? "?") (\(i["CFBundleVersion"] as? String ?? "?"))"
    }()

    static func last(in defaults: UserDefaults = .standard) -> WorldDiary? {
        defaults.data(forKey: key)
            .flatMap { try? JSONDecoder().decode(
                WorldDiary.self,
                from: $0
            ) }
    }
    func keep(in defaults: UserDefaults = .standard) {
        if let d = try? JSONEncoder().encode(self)
        { defaults.set(
            d,
            forKey: Self.key
        ) }
    }

    /// Asked once at each start: how the map begins, by whether the app went the last time while 3D was on the screen.
    static func start(in defaults: UserDefaults = .standard, build: String = app) -> Start {
        guard var d = last(in: defaults) else { return .asChosen }
        let start = d.start(build: build)
        d.keep(in: defaults)
        return start
    }

    /// The line to copy, with what phone this is.
    var line: String {
        var u = utsname()
        uname(&u)
        let phone = withUnsafeBytes(of: &u.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return line(phone: phone, system: "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)")
    }
}
