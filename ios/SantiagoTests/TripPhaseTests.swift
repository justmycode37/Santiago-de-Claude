// LOGIC_TEST
import CoreLocation
import XCTest
@testable import Santiago

/// Where the live tracking has the traveller, as the camera takes it, and how many stops are left.
final class TripPhaseTests: XCTestCase {
    private func at(_ km: Double) -> CLLocationCoordinate2D { .init(latitude: 46.9 + km / 111.195, longitude: 7.4) }
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    private func stop(_ km: Double) -> TripStop {
        TripStop(name: "S\(km)", station: "st:\(km)", km: km, arr: t0.timeIntervalSince1970 + km * 120, live: false, platform: "", position: at(km))
    }

    /// A walk, a ride of four stops, a change, a second ride, the last walk.
    private var plan: TripPlan {
        var ride = TripStep(index: 1, kind: .ride, line: LiveLine([at(0), at(3)]))
        ride.stops = [stop(0), stop(1), stop(2), stop(3)]
        ride.trips = ["A|D"]
        var second = TripStep(index: 3, kind: .ride, line: LiveLine([at(3), at(5)]))
        second.trips = ["B|D"]
        var last = TripStep(index: 4, kind: .walk, line: LiveLine([at(5), at(5.2)]))
        last.isFinal = true
        return TripPlan(steps: [TripStep(index: 0, kind: .walk, line: LiveLine([at(-0.2), at(0)])), ride,
                                TripStep(index: 2, kind: .change, line: LiveLine([at(3), at(3)])), second, last], destination: at(5.2), destinationName: "Z")
    }

    private func ride(_ trip: String) -> ARGuidanceContext.Ride {
        ARGuidanceContext.Ride(line: "9", destination: "X", tripID: trip, serviceDate: "D", boardingStopName: "", boardingLatitude: at(0).latitude, boardingLongitude: 7.4,
                               alightStopName: "", alightLatitude: at(3).latitude, alightLongitude: 7.4,
                               calls: [1.0, 2, 3].map { .init(latitude: at($0).latitude, longitude: 7.4, arrival: t0.addingTimeInterval($0 * 120)) })
    }
    private var context: ARGuidanceContext {
        ARGuidanceContext(rides: [ride("A"), ride("B")], destinationName: "Z", destinationLatitude: at(5.2).latitude, destinationLongitude: 7.4)
    }

    private func track(_ i: Int, _ kmIn: Double, missed: Int? = nil, arrived: Bool = false) -> TrackState {
        var t = TrackState(snap: TripSnap(cost: 0, d: 0, i: i, kmIn: kmIn, km: 0), version: 0)
        (t.missed, t.arrived) = (missed, arrived)
        return t
    }
    private func phase(_ t: TrackState?, place: TripPlace? = nil) -> TrackedTrip? { TrackedTrip(context, plan: plan, track: t, place: place) }

    func testPhases() {
        XCTAssertEqual(phase(track(0, 0.1))?.phase, .board(0), "on the way to the first stop")
        XCTAssertEqual(phase(track(1, 0.05))?.phase, .board(0), "at the stop, not moving off yet")
        XCTAssertEqual(phase(track(1, 0.9))?.phase, .ride(0))
        XCTAssertEqual(phase(track(2, 0))?.phase, .board(1), "at the change")
        XCTAssertEqual(phase(track(4, 0.05))?.phase, .walk)
        XCTAssertEqual(phase(track(4, 0.2, arrived: true))?.phase, .arrived)
        XCTAssertEqual(phase(track(1, 0.02, missed: 1))?.phase, .board(0), "it left without you: its stop stays")
        XCTAssertNil(phase(nil))
        XCTAssertNil(phase(nil, place: TripPlace(i: 1, kmIn: 1)), "on a ride by the timetable alone: the camera decides itself")
        var other = context
        other.rides = [ride("C")]
        XCTAssertNil(TrackedTrip(other, plan: plan, track: track(1, 0.9), place: nil), "another journey is followed")
    }

    func testStopsLeft() {
        XCTAssertEqual(phase(track(1, 0.9))?.stopsLeft, 3)
        XCTAssertEqual(phase(track(1, 0.97))?.stopsLeft, 2, "within 50 m of a stop is past it")
        XCTAssertEqual(phase(track(1, 2.5))?.stopsLeft, 1)
        let r = ride("A")
        XCTAssertEqual(r.stopsLeft(now: t0, at: at(0.5)), 3)
        XCTAssertEqual(r.stopsLeft(now: t0, at: at(1.4)), 2)
        XCTAssertEqual(r.stopsLeft(now: t0, at: at(1.96)), 1)
        XCTAssertEqual(r.stopsLeft(now: t0.addingTimeInterval(130), at: nil), 2)
        XCTAssertEqual(r.stopsLeft(now: t0.addingTimeInterval(400), at: nil), 0)
        var bare = r
        bare.calls = []
        XCTAssertNil(bare.stopsLeft(now: t0, at: nil))
    }
}
