import CoreLocation
import Foundation

// A walk of the journey as the 3D station view shows it (src/app/station-walk.ts): from the way in, a platform or the start to
// the train, or from it to the way out, with the train that is boarded or left.

nonisolated extension JourneyTimeline {
    private func point(_ c: Kante_V1_StopCall, _ at: PlatformPoint?) -> Station3DPoint {
        let ref = c.quay.label.isEmpty ? at?.edge?.ref ?? "" : c.quay.label
        if !ref.isEmpty { return .platform(uic: c.uic, ref: ref) }
        let pos = at?.coordinate ?? c.quay.pos.coordinate
        return .coordinate(latitude: pos.latitude, longitude: pos.longitude, level: at?.edge?.level.map { Double($0) })
    }
    private func point(_ c: CLLocationCoordinate2D) -> Station3DPoint { .coordinate(latitude: c.latitude, longitude: c.longitude) }
    private func stepOf(ride n: Int) -> JourneyStep? { steps.first { $0.kind == .ride && $0.ride == n } }

    /// The train of ride `n` at one of its ends; nil for other vehicles and without a platform.
    func train(ofRide n: Int, role: Station3DTrain.Role) -> Station3DTrain? {
        let r = rides[n], first = r.legs[0], leg = role == .board ? first : r.legs[r.legs.count - 1]
        guard r.mode == .rail, !(role == .board ? r.from : r.to).quay.label.isEmpty else { return nil }
        func end(_ c: Kante_V1_StopCall) -> CoachPlan.RideEnd {
            .init(uic: c.uic, ref: c.quay.label, sectors: c.quay.hasSectors ? c.quay.sectors : "", name: c.stopName, modelKey: StationModels.model(for: c))
        }
        let ride = CoachPlan.Ride(board: end(r.from), alight: end(r.to), through: r.legs.count == 1, operatorName: leg.line.operator,
                                  number: leg.hasNumber ? leg.number : "", date: leg.serviceDate)
        return Station3DTrain(role: role, ride: ride, line: r.line.label, headsign: r.headsign, departure: (r.from.timetabledDep ?? r.from.expectedDep).map { Date(kante: $0) })
    }

    /// The 3D view of walk `i`; nil where none of its stations is modelled. `here`: the traveller, where the trip starts at them.
    func stationRequest(_ i: Int, here: CLLocationCoordinate2D?, to end: CLLocationCoordinate2D?) -> Station3DRequest? {
        guard steps.indices.contains(i), steps[i].isFoot else { return nil }
        let st = steps[i], line = st.lines.flatMap { $0 }
        if st.kind == .change {
            let a = rides[st.from!], b = rides[st.next!], ka = StationModels.model(for: a.to), kb = StationModels.model(for: b.from)
            guard let key = kb ?? ka else { return nil }
            guard let from = ka == key ? point(a.to, stepOf(ride: st.from!)?.arrAt) : (line.first ?? st.off).map(point),
                  let to = kb == key ? point(b.from, stepOf(ride: st.next!)?.depAt) : (line.last ?? st.on).map(point) else { return nil }
            return Station3DRequest(stationID: kb == key ? b.from.uic : a.to.uic, from: from, to: to,
                                    train: kb == key ? train(ofRide: st.next!, role: .board) : train(ofRide: st.from!, role: .alight))
        }
        if let n = st.next {
            let stop = rides[n].from
            guard StationModels.model(for: stop) != nil else { return nil }
            guard let start = (st.via == nil ? here : nil) ?? line.first else { return nil }
            return Station3DRequest(stationID: stop.uic, from: point(start), to: point(stop, stepOf(ride: n)?.depAt), train: train(ofRide: n, role: .board))
        }
        guard let n = st.from ?? st.prevRide, StationModels.model(for: rides[n].to) != nil, let end = (st.isFinal ? end : nil) ?? line.last ?? st.end else { return nil }
        return Station3DRequest(stationID: rides[n].to.uic, from: point(rides[n].to, stepOf(ride: n)?.arrAt), to: point(end), train: train(ofRide: n, role: .alight))
    }
}
