// LOGIC_TEST
import CoreLocation
import XCTest
@testable import Santiago

/// Where the live tracking has the traveller, as the camera takes it, and how many stops are left.
final class TripPhaseTests: XCTestCase {
    private func at(_ km: Double) -> CLLocationCoordinate2D {
        .init(latitude: 46.9 + km / 111.195, longitude: 7.4)
    }
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    /// A walk, a ride of four stops, a change, a second ride, the last walk.
    private var plan: TrackedPlan {
        let t = t0.timeIntervalSince1970
        return TrackedPlan(
            steps: [
                .init(),
                .init(isRide: true, trips: ["A|D"], boardedKm: 0.3, stops: [0, 1, 2, 3], departs: t, arrives: t + 360),
                .init(),
                .init(isRide: true, trips: ["B|D"], boardedKm: 0.3),
                .init(isFinal: true)
            ],
            end: t + 1200
        )
    }

    private func ride(_ trip: String) -> ARGuidanceContext.Ride {
        ARGuidanceContext.Ride(
            line: "9",
            destination: "X",
            tripID: trip,
            serviceDate: "D",
            boardingStopName: "",
            boardingLatitude: at(0).latitude,
            boardingLongitude: 7.4,
            alightStopName: "",
            alightLatitude: at(3).latitude,
            alightLongitude: 7.4,
            calls: [1.0, 2, 3].map { .init(
                latitude: at($0).latitude,
                longitude: 7.4,
                arrival: t0.addingTimeInterval($0 * 120)
            ) }
        )
    }
    private var context: ARGuidanceContext {
        ARGuidanceContext(
            journeyID: "J",
            rides: [ride("A"), ride("B")],
            destinationName: "Z",
            destinationLatitude: at(5.2).latitude,
            destinationLongitude: 7.4
        )
    }

    private func track(_ i: Int, _ kmIn: Double, missed: Int? = nil, arrived: Bool = false) -> TrackState {
        var t = TrackState(snap: TripSnap(cost: 0, d: 0, i: i, kmIn: kmIn, km: 0), version: 0)
        (t.missed, t.arrived) = (missed, arrived)
        return t
    }
    private func phase(
        _ t: TrackState?,
        place: StepPlace? = nil,
        following: String? = "J",
        at s: Double = 0,
        waiting: Int? = nil
    ) -> TrackedTrip? {
        TrackedTrip(
            context,
            following: following,
            plan: plan,
            track: t,
            place: place,
            now: t0.timeIntervalSince1970 + s,
            waiting: waiting
        )
    }

    func testPhases() {
        XCTAssertEqual(phase(track(0, 0.1))?.phase, .board(0), "on the way to the first stop")
        XCTAssertEqual(phase(track(1, 0.05))?.phase, .board(0), "at the stop, not moving off yet")
        XCTAssertEqual(phase(track(1, 0.9))?.phase, .ride(0))
        XCTAssertEqual(phase(track(2, 0))?.phase, .board(1), "at the change")
        XCTAssertEqual(phase(track(4, 0.05))?.phase, .walk)
        XCTAssertEqual(phase(track(4, 0.2, arrived: true))?.phase, .arrived)
        XCTAssertEqual(phase(track(1, 0.02, missed: 1))?.phase, .board(0), "it left without you: its stop stays")
        XCTAssertNil(phase(nil))
        XCTAssertEqual(phase(track(1, 0.25))?.phase, .board(0), "a train may stop far along its platform")
        var other = context
        other.rides = [ride("C")]
        XCTAssertNil(
            TrackedTrip(other, following: "J", plan: plan, track: track(1, 0.9), place: nil, now: 0),
            "a ride the context does not have"
        )
    }

    func testAnotherJourneyIsFollowed() {
        // the camera is opened on one journey while the tracking follows another: nothing of that one counts
        for t in [track(0, 0.1), track(1, 0.9), track(4, 0.05), track(4, 0.2, arrived: true)] {
            XCTAssertNil(phase(t, following: "other"), "step \(t.i), arrived \(t.arrived)")
            XCTAssertNil(phase(t, following: nil))
        }
        XCTAssertNil(phase(nil, place: StepPlace(i: 4, kmIn: 0.2), following: "other", at: 9000))
        var unnamed = context
        unnamed.journeyID = nil
        XCTAssertNil(
            TrackedTrip(unnamed, following: nil, plan: plan, track: track(4, 0.05), place: nil, now: 0),
            "no journey is not the same journey"
        )
    }

    func testWithoutGPSTheLiveTimesDecide() {
        let on = StepPlace(i: 1, kmIn: 0.4)
        XCTAssertEqual(phase(nil, place: on, at: 100)?.phase, .board(0), "two minutes' grace on the platform")
        XCTAssertEqual(phase(nil, place: on, at: 130)?.phase, .ride(0))
        XCTAssertEqual(phase(nil, place: on, at: 130, waiting: 0)?.phase, .board(0), "the board has it coming still")
        XCTAssertEqual(phase(track(1, 0.9), waiting: 0)?.phase, .board(0))
        XCTAssertEqual(phase(nil, place: StepPlace(i: 4, kmIn: 0.2), at: 9000)?.phase, .walk)
        XCTAssertEqual(
            phase(nil, place: StepPlace(i: 4, kmIn: 0.2), at: 9000, waiting: 1)?.phase,
            .board(1),
            "not over while the ride has not come"
        )
    }

    // MARK: The live board

    private func run(dep s: Double, quay: String = "Q4", label: String = "4") -> BoardEntry {
        BoardEntry(
            tripID: "A",
            serviceDate: "D",
            line: "9",
            headsign: "X",
            quayID: quay,
            quayLabel: label,
            state: .approaching,
            etaS: s,
            dep: t0.timeIntervalSince1970 + s,
            servesTo: true,
            live: true
        )
    }

    func testALateRideKeepsItsPlatform() {
        // underground, no fix; the ride planned for t0 is later and later
        var c = context
        c.rides = [ride("A")]
        (c.rides[0].departure, c.rides[0].arrival) = (t0, t0.addingTimeInterval(600))
        XCTAssertEqual(
            ARPhase.of(c, now: t0.addingTimeInterval(121), location: nil),
            .ride(0),
            "by the timetable alone it has gone"
        )
        for s in [121.0, 700, 1201, 4000] {
            XCTAssertEqual(
                ARPhase.of(c, now: t0.addingTimeInterval(s), location: nil, waiting: 0),
                .board(0),
                "the board has it coming at \(s) s"
            )
        }
        // the board is not to be had any more: the last time it gave stands
        XCTAssertFalse(c.rides[0].follow(run(dep: 900)))
        XCTAssertEqual(c.rides[0].departure, t0.addingTimeInterval(900))
        XCTAssertEqual(c.rides[0].arrival, t0.addingTimeInterval(1500), "and it gets there as much later")
        XCTAssertEqual(c.rides[0].calls.last?.arrival, t0.addingTimeInterval(360 + 900))
        XCTAssertEqual(ARPhase.of(c, now: t0.addingTimeInterval(1000), location: nil), .board(0))
        XCTAssertEqual(ARPhase.of(c, now: t0.addingTimeInterval(1021), location: nil), .ride(0))
        XCTAssertEqual(
            ARPhase.of(c, now: t0.addingTimeInterval(1700), location: nil),
            .ride(0),
            "not over by the arrival it was planned to have"
        )
    }

    func testAnotherPlatformIsANewTarget() {
        var r = ride("A")
        (r.quayID, r.quayLabel, r.quayNoun) = ("Q4", "4", "Platform")
        r.approach = [.init(latitude: 46.9, longitude: 7.4), .init(latitude: 46.901, longitude: 7.4)]
        XCTAssertFalse(r.follow(run(dep: 60)), "the same platform")
        XCTAssertTrue(r.boardingKnown && !r.approach.isEmpty)
        XCTAssertTrue(r.follow(run(dep: 60, quay: "Q7", label: "7")))
        XCTAssertEqual(r.boardingPointName, "Platform 7")
        XCTAssertEqual(r.rideToBoard.quayID, "Q7")
        XCTAssertFalse(r.boardingKnown, "no way and no distance until its place is known")
        XCTAssertTrue(r.approach.isEmpty, "the way led to the old one")
        r.board(at: at(0.1))
        XCTAssertTrue(r.boardingKnown)
        XCTAssertEqual(r.boardingLatitude, at(0.1).latitude)
        XCTAssertFalse(r.follow(run(dep: 60, quay: "Q7", label: "7")), "and stays")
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
