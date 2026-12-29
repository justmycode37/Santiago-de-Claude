import Foundation
import Synchronization
import Testing
import UIKit
@testable import Santiago

/// The vehicles' pictures from above, for the flat map: how they come, and when they go.
@MainActor struct VehicleTopsTests {
    private final class Clock { var now = 100.0 }
    /// Which files were read, how many at once, and whether there are any.
    private final class Files: Sendable {
        struct State { var read: [String] = [], open = 0, most = 0, isThere = true, hasWalls = true }
        let state = Mutex(State())
        var files: TrafficModels.Files {
            { [self] name in
                let (isThere, hasWalls) = state.withLock { s in s.read.append(name); s.open += 1; s.most = max(
                    s.most,
                    s.open
                ); return (s.isThere, s.hasWalls) }
                Thread.sleep(forTimeInterval: 0.05)
                defer { state.withLock { $0.open -= 1 } }
                return isThere ? VehicleRosterTests.file(name).map { hasWalls ? $0 : Self.withoutPages($0) } : nil
            }
        }
        /// A file whose painted pages are damaged: its roofs can be read, its walls cannot.
        private static func withoutPages(_ d: Data) -> Data {
            guard let m = try? VehicleModel(d) else { return d }
            let head = d.withUnsafeBytes { Int($0.loadUnaligned(fromByteOffset: 4, as: UInt32.self)) }
            var d = Data(d)
            for p in m.head.pages { let at = 8 + head + p.data[0]; d.resetBytes(in: at ..< at + p.data[1]) }
            return d
        }
        var read: [String] { state.withLock { $0.read } }
    }
    private let clock = Clock(), files = Files(), fleet: VehicleRoster
    private let cars: [Int]

    init() throws {
        let all = try #require(VehicleRoster.shared)
        // one car each of five files
        cars = try ["bus-post", "sbb-ic2000", "bvb-flexity", "sbb-rabe501", "vbz-cobra"].map { f in try #require(
            all.cars.firstIndex { $0.file == f },
            "\(f)"
        ) }
        fleet = all
    }
    private func tops(_ limit: Int = 12 << 20) -> VehicleTops {
        VehicleTops(
            limit: limit,
            files: files.files,
            clock: { [clock] in clock.now }
        )
    }
    private func until(_ isDone: () -> Bool) async -> Bool {
        for _ in 0 ..< 2000 { if isDone() { return true }; try? await Task.sleep(for: .milliseconds(5)) }
        return false
    }

    @Test func twoFilesAreReadAtATime() async throws {
        let t = tops()
        #expect(cars.allSatisfy { !t.has($0) && t.isComing($0) })
        #expect(await until { cars.map(t.has).allSatisfy(\.self) })
        #expect(files.state.withLock { $0.most } <= 2 && files.read.count == cars.count)
        for c in cars {
            let p = try #require(t.picture(c)), car = fleet.cars[c]
            #expect(
                abs(Double(p.width) / Double(p.height) / (car.length / car.width) - 1) < 0.25,
                "\(car.id): \(p.width) × \(p.height)"
            )
        }
        #expect(t.bytes > 0 && cars.allSatisfy { !t.isComing($0) })
    }

    /// Every car of every vehicle there is has pictures of its roof and its sides, as long and as high as it is, and of its ends where it has a cab.
    @Test func everyCarHasItsWalls() async throws {
        let t = VehicleTops(files: { VehicleRosterTests.file($0) }),
            all = Dictionary(grouping: fleet.cars.indices) { fleet.cars[$0].file }
        var wrong: [String] = []
        // (two files at a time are read: as many are asked for, and what has been looked at may go)
        for (file, cars) in all.sorted(by: { $0.key < $1.key }) {
            guard await until({ cars.map { t.has($0, walls: true) }.allSatisfy(\.self) })
            else { wrong.append(file); continue }
            for n in cars {
                let c = fleet.cars[n]
                guard let top = t.picture(n), let w = t.walls(n) else { wrong.append("\(file) \(c.id)"); continue }
                for p in [w.side, w.left]
                    where abs(Double(p.width) / Double(p.height) / (c.length / c.height) - 1) > 0.3
                {
                    wrong.append("\(file) \(c.id): \(p.width) × \(p.height), \(c.length) × \(c.height) m")
                }
                if top.width < 8 { wrong.append("\(file) \(c.id): no roof") }
            }
        }
        #expect(wrong.isEmpty, "\(wrong.count): \(wrong.prefix(20))")
    }

    /// Those in the last picture stay, however many they are; of the others only as many as there is room for.
    @Test func thoseNotSeenGo() async throws {
        let t = tops(1)
        #expect(await until { cars[..<2].map(t.has).allSatisfy(\.self) })
        clock.now += 10
        #expect(await until { t.has(cars[2]) })
        #expect(t.picture(cars[2]) != nil && t.picture(cars[0]) == nil && t.picture(cars[1]) == nil)
        // with room for all they stay, until the system wants it back
        let u = tops()
        #expect(await until { cars[..<2].map(u.has).allSatisfy(\.self) })
        clock.now += 10
        #expect(await until { u.has(cars[2]) } && u.picture(cars[0]) != nil)
        NotificationCenter.default.post(name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
        #expect(await until { u.picture(cars[0]) == nil } && u.picture(cars[2]) != nil)
        // and are read again when they are seen again
        #expect(await until { u.has(cars[0]) })
    }

    /// What is in the picture, drawn from its own a while ago, is not the first to go.
    @Test func whatIsSeenStays() async throws {
        let t = tops()
        #expect(await until { cars[..<2].map(t.has).allSatisfy(\.self) })
        clock.now += 10
        t.see(cars[1])
        NotificationCenter.default.post(name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
        #expect(await until { t.picture(cars[0]) == nil } && t.picture(cars[1]) != nil)
        // (and nothing is read for it)
        t.see(cars[2])
        #expect(files.read.count == 2 && !t.has(cars[0]))
    }

    /// What cannot be read is not asked for in every frame.
    @Test func aBrokenFileIsLeftForAWhile() async throws {
        let t = tops()
        files.state.withLock { $0.isThere = false }
        #expect(!t.has(cars[0]))
        #expect(await until { !t.isComing(cars[0]) })
        for _ in 0 ..< 5 { #expect(!t.has(cars[0])) }
        #expect(files.read.count == 1 && t.picture(cars[0]) == nil)
        files.state.withLock { $0.isThere = true }
        clock.now += 31
        #expect(await until { t.has(cars[0]) } && files.read.count == 2)
    }

    /// The map is tilted: the walls of what is there already are read. Meanwhile its roof stays, and it says that more is to come, also while it waits for its turn behind two others.
    @Test func roofsStayWhileTheWallsAreRead() async throws {
        let t = tops()
        #expect(await until { cars.map(t.has).allSatisfy(\.self) })
        for c in cars {
            #expect(!t.has(c, walls: true) && t.isComing(c, walls: true) && t.picture(c) != nil && t.has(c))
        }
        var gone = 0, quiet = 0
        #expect(await until {
            for c in cars where !t.has(c, walls: true) {
                if t.picture(c) == nil { gone += 1 }
                if !t.isComing(c, walls: true) { quiet += 1 }
            }
            return cars.allSatisfy { t.walls($0) != nil }
        })
        #expect(gone == 0 && quiet == 0 && cars.allSatisfy { !t.isComing($0, walls: true) })
        let bytes = t.bytes
        clock.now += 10
        t.keep(0)
        #expect(t.has(cars[0]) || t.bytes < bytes)
    }

    /// Walls that cannot be read are not there, whatever was asked for; the roof is, and nobody waits. After a while they are tried again.
    @Test func wallsThatFailAreNotThere() async throws {
        let t = tops()
        files.state.withLock { $0.hasWalls = false }
        #expect(!t.has(cars[0], walls: true))
        #expect(await until { !t.isComing(cars[0], walls: true) })
        for _ in 0 ..< 5 { #expect(!t.has(cars[0], walls: true) && t.has(cars[0]) && t.walls(cars[0]) == nil) }
        #expect(files.read.count == 1)
        files.state.withLock { $0.hasWalls = true }
        clock.now += 31
        #expect(await until { t.has(cars[0], walls: true) } && files.read.count == 2 && t.walls(cars[0]) != nil)
    }
}
