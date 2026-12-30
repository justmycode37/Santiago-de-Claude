// LOGIC_TEST
import Foundation
import SwiftProtobuf
import Testing
@testable import Santiago

/// The departures round you that are kept for the next start: what is left of an answer, how old they may be, and that they stay deleted.
@MainActor @Suite(.serialized) struct NearbyKeptTests {
    init() throws {
        try RulesDoor.open()
    }

    private func defaults() -> UserDefaults {
        let name = "nearby-kept-\(UUID().uuidString)", d = UserDefaults(suiteName: name)!
        d.removePersistentDomain(forName: name)
        return d
    }

    private func response(
        _ offsetsMin: [Int],
        base: Double,
        quayID: String = "",
        quays: [Kante_V1_Quay] = [],
        plannedLabel: String? = nil
    ) -> Kante_V1_DeparturesResponse {
        var r = Kante_V1_DeparturesResponse()
        r.quays = quays
        r.departures = offsetsMin.enumerated().map { i, m in
            var d = Kante_V1_Departure()
            d.tripID = "t\(i)"
            d.headsign = "Thun"
            d.live = true
            d.dep = UInt32(base + Double(m) * 60)
            d.line.mode = .rail
            d.line.category = "S"
            d.line.name = "S\(i + 1)"
            if !quayID.isEmpty { d.quayID = quayID }
            if let plannedLabel { d.plannedLabel = plannedLabel }
            return d
        }
        return r
    }

    @Test func packsUpcomingDeparturesAndRoundTrips() async throws {
        let d = defaults(), base = 1_800_000_000.0
        let raw = response([-10, -2, 0, 5, 15, 30], base: base)
        let packed = try #require(NearbyKept.pack(raw, now: base))
        let decoded = try Kante_V1_DeparturesResponse(serializedBytes: packed)
        // -10 min and -2 min are past the 30 s grace window and dropped; 0, +5, +15, +30 stay.
        #expect(decoded.departures.count == 4)

        let snap = NearbyKept(isRough: false, at: base, entries: [
            .init(id: "8507000", name: "Bern", lat: 46.949, lon: 7.439, board: packed)
        ])
        #expect(await snap.writeIfCurrent(generation: NearbyKept.generation(of: d), d))
        let read = try #require(NearbyKept.read(d))
        #expect(read.entries.count == 1 && read.entries[0].id == "8507000")
        #expect(read.isValid(at: base + 600))
        #expect(!read.isValid(at: base + NearbyKept.maxS + 1))
    }

    /// Settings › Privacy says so.
    @Test func afterTwelveHoursTheyGoFromTheDevice() async throws {
        let d = defaults(), base = 1_800_000_000.0, packed = try #require(NearbyKept.pack(
            response([5], base: base),
            now: base
        ))
        let snap = NearbyKept(
            isRough: false,
            at: base,
            entries: [.init(id: "8507000", name: "Bern", lat: 46.949, lon: 7.439, board: packed)]
        )
        #expect(await snap.writeIfCurrent(generation: NearbyKept.generation(of: d), d))
        #expect(NearbyKept.current(d, now: base + 11.9 * 3600) != nil && d.data(forKey: NearbyKept.key) != nil)
        #expect(NearbyKept.current(d, now: base + 12 * 3600) == nil && d.data(forKey: NearbyKept.key) == nil)
        d.set(Data("{}".utf8), forKey: NearbyKept.key)
        #expect(
            NearbyKept.current(d, now: base) == nil && d.data(forKey: NearbyKept.key) == nil,
            "nor does what cannot be read stay"
        )
    }

    @Test func whereNoStopHasDeparturesTheOldOnesGo() async throws {
        let d = defaults(), base = 1_800_000_000.0, packed = try #require(NearbyKept.pack(
            response([5], base: base),
            now: base
        )), g = NearbyKept.generation(of: d)
        #expect(NearbyKept.pack(response([], base: base), now: base) == nil)
        await NearbyKept(
            isRough: false,
            at: base,
            entries: [.init(id: "8507000", name: "Bern", lat: 46.949, lon: 7.439, board: packed)]
        ).writeIfCurrent(generation: g, d)
        #expect(await !NearbyKept(isRough: false, at: base + 60, entries: [])
            .writeIfCurrent(generation: g - 1, d) && NearbyKept.read(d) != nil)
        #expect(await NearbyKept(isRough: false, at: base + 60, entries: []).writeIfCurrent(generation: g, d) && d
            .data(forKey: NearbyKept.key) == nil)
    }

    @Test func sortsByDepartureBeforeCappingAndPreservesReferencedQuays() throws {
        let base = 1_800_000_000.0
        var usedQuay = Kante_V1_Quay()
        usedQuay.id = "q7"
        usedQuay.label = "7"
        usedQuay.sectors = "A"
        usedQuay.precision = .edge
        var unusedQuay = Kante_V1_Quay()
        unusedQuay.id = "q99"
        unusedQuay.label = "99"
        unusedQuay.precision = .edge

        // 60 departures in reverse order so the soonest (+1 min) sits after index 48.
        let offsets = Array((1 ... 60).reversed())
        let raw = response(offsets, base: base, quayID: "q7", quays: [usedQuay, unusedQuay], plannedLabel: "5")
        let packed = try #require(NearbyKept.pack(raw, now: base))
        let decoded = try Kante_V1_DeparturesResponse(serializedBytes: packed)

        #expect(decoded.departures.count == NearbyKept.maxDepartures)
        #expect(decoded.departures.first?.dep == UInt32(base + 60), "must sort by dep before capping to maxDepartures")
        #expect(decoded.departures.last?.dep == UInt32(base + Double(NearbyKept.maxDepartures) * 60))
        #expect(decoded.quays.map(\.id) == ["q7"], "referenced quays must be kept and unused quays dropped")

        let board = DepartureBoard.board(decoded)
        #expect(board.first?.platform == "7A")
        #expect(board.first?.plannedPlatform == "5")
    }

    @Test func keptBoardAlwaysShowsAsOfAndNeverFakesLive() throws {
        let base = 1_800_000_000.0
        let raw = response([5, 12], base: base)
        let savedAt = Date(timeIntervalSince1970: base)
        let board = NearbyBoard(departures: DepartureBoard.board(raw), at: savedAt, isKept: true)

        // Even 1 second after saving, what was kept must still carry `asOf` (no live green dot).
        switch NearbyBoard.shown(board, failed: false, now: savedAt.addingTimeInterval(1)) {
        case .departures(let services, let asOf):
            #expect(!services.isEmpty && asOf == savedAt)
        default:
            Issue.record("expected stale departures with asOf")
        }

        // Once all cached departures have left, show loading rather than claiming "no departures".
        switch NearbyBoard.shown(board, failed: false, now: savedAt.addingTimeInterval(3600)) {
        case .loading: break
        default: Issue.record("expected loading when all kept departures have departed")
        }
    }

    @Test func forgetClearsDefaultsBumpsGenerationAndBlocksStaleWrite() async {
        let d = defaults(), base = 1_800_000_000.0
        let before = NearbyKept.deletions(of: d), other = defaults(), others = NearbyKept.deletions(of: other)
        let genBefore = NearbyKept.generation(of: d)
        let packed = NearbyKept.pack(response([5], base: base), now: base)!
        let snap = NearbyKept(isRough: false, at: base, entries: [
            .init(id: "8507000", name: "Bern", lat: 46.949, lon: 7.439, board: packed)
        ])
        #expect(await snap.writeIfCurrent(generation: genBefore, d))
        #expect(NearbyKept.read(d) != nil)

        NearbyKept.forget(d)
        #expect(NearbyKept.read(d) == nil)
        #expect(NearbyKept.deletions(of: d) == before + 1)
        #expect(NearbyKept.deletions(of: other) == others, "each place they are kept in counts for itself")
        // (it was about to be written as they were deleted)
        #expect(await !snap.writeIfCurrent(generation: genBefore, d))
        #expect(NearbyKept.read(d) == nil)
    }

    /// SwiftUI hears of each change of the defaults on the thread that makes it, and waits there for a lock of its own: away from the main thread that can be for ever.
    @Test func nothingIsWrittenAwayFromTheMainThread() async throws {
        nonisolated final class Seen: @unchecked Sendable {
            let lock = NSLock()
            var main = 0, others = 0
        }
        let d = defaults(), base = 1_800_000_000.0, seen = Seen(), packed = try #require(NearbyKept.pack(
            response([5], base: base),
            now: base
        ))
        let watch = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification,
            object: d,
            queue: nil
        ) { _ in
            seen.lock.withLock { if Thread.isMainThread { seen.main += 1 } else { seen.others += 1 } }
        }
        defer { NotificationCenter.default.removeObserver(watch) }
        nonisolated(unsafe) let there = d
        let snap = NearbyKept(
            isRough: false,
            at: base,
            entries: [.init(id: "8507000", name: "Bern", lat: 46.949, lon: 7.439, board: packed)]
        ), g = NearbyKept.generation(of: d)
        #expect(await Task.detached { await snap.writeIfCurrent(generation: g, there) }.value)
        #expect(NearbyKept.read(d) != nil)
        #expect(seen.lock.withLock { seen.main } > 0 && seen.lock.withLock { seen.others } == 0)
    }
}
