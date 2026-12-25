// LOGIC_TEST
import Foundation
import SwiftProtobuf
import Testing
@testable import Santiago

/// Persisted nearby departure snapshots: round-trip, trimming, staleness, and deletion.
struct NearbyKeptTests {
    private func defaults() -> UserDefaults {
        let name = "nearby-kept-\(UUID().uuidString)", d = UserDefaults(suiteName: name)!
        d.removePersistentDomain(forName: name)
        return d
    }

    private func response(_ offsetsMin: [Int], base: Double) -> Kante_V1_DeparturesResponse {
        var r = Kante_V1_DeparturesResponse()
        r.departures = offsetsMin.enumerated().map { i, m in
            var d = Kante_V1_Departure()
            d.tripID = "t\(i)"
            d.headsign = "Thun"
            d.live = true
            d.dep = UInt32(base + Double(m) * 60)
            d.line.category = "S"
            d.line.number = "\(i + 1)"
            return d
        }
        return r
    }

    @Test func packsUpcomingDeparturesAndRoundTrips() throws {
        let d = defaults(), base = 1_800_000_000.0
        let raw = response([-10, -2, 0, 5, 15, 30], base: base)
        let packed = try #require(NearbyKept.pack(raw, now: base))
        let decoded = try Kante_V1_DeparturesResponse(serializedBytes: packed)
        // -10 min and -2 min are past the 30 s grace window and dropped; 0, +5, +15, +30 stay.
        #expect(decoded.departures.count == 4)

        let snap = NearbyKept(lat: 46.949, lon: 7.439, isRough: false, at: base, entries: [
            .init(id: "8507000", name: "Bern", lat: 46.949, lon: 7.439, distance: 40, board: packed)
        ])
        snap.write(d)
        let read = try #require(NearbyKept.read(d))
        #expect(read.entries.count == 1 && read.entries[0].id == "8507000")
        #expect(read.isValid(at: base + 600))
        #expect(!read.isValid(at: base + NearbyKept.maxS + 1))
    }

    @Test func capsStoredDeparturesAtLimit() throws {
        let base = 1_800_000_000.0
        let raw = response(Array(1...90), base: base)
        let packed = try #require(NearbyKept.pack(raw, now: base))
        let decoded = try Kante_V1_DeparturesResponse(serializedBytes: packed)
        #expect(decoded.departures.count == NearbyKept.maxDepartures)
    }

    @Test func keptBoardAlwaysShowsAsOfAndNeverFakesLive() throws {
        let base = 1_800_000_000.0
        let raw = response([5, 12], base: base)
        let savedAt = Date(timeIntervalSince1970: base)
        let board = NearbyBoard(departures: DepartureBoard.board(raw), at: savedAt, isKept: true)

        // Even 1 second after saving, a hydrated snapshot must still carry `asOf` (no live green dot).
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

    @MainActor @Test func forgetClearsDefaultsAndIncrementsDeletions() {
        let d = defaults(), base = 1_800_000_000.0
        let before = NearbyKept.deletions
        let packed = NearbyKept.pack(response([5], base: base), now: base)!
        NearbyKept(lat: 46.949, lon: 7.439, isRough: false, at: base, entries: [
            .init(id: "8507000", name: "Bern", lat: 46.949, lon: 7.439, distance: 40, board: packed)
        ]).write(d)
        #expect(NearbyKept.read(d) != nil)
        NearbyKept.forget(d)
        #expect(NearbyKept.read(d) == nil)
        #expect(NearbyKept.deletions == before + 1)
    }
}
