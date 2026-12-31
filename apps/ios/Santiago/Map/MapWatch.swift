import Foundation
import QuartzCore

/// Watches the map in 3D on this iPhone: keeps its diary (`MapDiary`), and says so when the phone cannot keep up with it.
final class MapWatch {
    /// It is enough: the map goes flat.
    var tooMuch: () -> Void = {}
    private(set) var diary: MapDiary
    private let defaults: UserDefaults
    private var patience = MapPatience(), isOpen = false, isNew = true
    private var pace = DiaryPace()
    private var lookedAt = 0.0, askedAt: Double?
    /// When the last frame of a map on its way was.
    private var movedAt: Double?

    init(_ defaults: UserDefaults = .standard) {
        (self.defaults, diary) = (defaults, MapDiary(build: MapDiary.app))
        if let last = MapDiary.last(in: defaults), last.build == diary.build { diary.falls = last.falls }
    }

    /// The app is not in front: from here on it may be ended at any time, by the system or by hand, and that says nothing.
    var isAway = false { didSet { if isAway { close() } } }
    /// Another page is in front of the map: 3D is not on the screen, whatever is made for it (`EarlyMap` keeps an eye on that).
    var isBehind = false { didSet { if isBehind { close() } } }

    /// The engine has drawn.
    /// - Parameters:
    ///   - isWhole: all in sight is there
    ///   - due: seconds from one frame of the screen to the next
    func frame(_ now: Double, isMoving: Bool, is3D: Bool, isWhole: Bool, due: Double) {
        guard is3D, !isAway, !isBehind else { close(); return }
        if !isOpen { open(now) }
        if isMoving, let movedAt {
            diary.frame(interval: now - movedAt, due: due)
            if patience.frame(interval: now - movedAt, due: due) { tooMuch() }
        }
        movedAt = isMoving ? now : nil
        if let askedAt, isWhole {
            (diary.loaded, self.askedAt) = (now - askedAt, nil)
            save(now)
        }
        if now - lookedAt > 3 {
            look(now)
            if pace.isDue(now, memory: diary.memory) { write(now) }
        }
    }

    private func open(_ now: Double) {
        if isNew { (diary.began, isNew) = (.now, false) }
        if diary.loaded == nil { askedAt = now }
        (isOpen, diary.isOpen, lookedAt) = (true, true, now)
        pace.begin()
        save(now)
    }

    /// 3D is not on the screen any more: the map is flat, or another page or app is in front of it.
    func close() {
        // (what was not there by then is not waited for: the time would say nothing)
        (askedAt, movedAt) = (nil, nil)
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

extension MapDiary {
    private static let key = "santiago.world.diary"

    /// Version and build of the app that runs.
    nonisolated static let app: String = {
        let i = Bundle.main.infoDictionary ?? [:]
        return "\(i["CFBundleShortVersionString"] as? String ?? "?") (\(i["CFBundleVersion"] as? String ?? "?"))"
    }()

    static func last(in defaults: UserDefaults = .standard) -> MapDiary? {
        defaults.data(forKey: key)
            .flatMap { try? JSONDecoder().decode(
                MapDiary.self,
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
