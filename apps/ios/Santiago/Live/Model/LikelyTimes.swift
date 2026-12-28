import Foundation

nonisolated extension VehicleHop {
    /// When a train most likely really leaves and arrives. The railways' forecasts lean one way: measured on 28 December 2026 at 14 stations against the times measured there afterwards (735 departures
    /// and 757 arrivals), long-distance trains leave 21 s later than the last forecast says and arrive 24 s earlier, regional ones 14 s later and 8 s earlier (the medians). What has been measured
    /// stays. A little less than that is taken off, so that it holds on another day too.
    private static let long = (dep: 18.0, arr: -22.0), regional = (dep: 12.0, arr: -6.0)
    /// How much shorter a hop may get by it.
    private static let shorter = 0.9

    /// - Parameter isRidden: it belongs to the journey under way. Its times are those that the ride's progress, "Get off" and the Live Activity go by, as the engine told them: one truth for all of
    ///   them, where no position says better (a tunnel).
    func likely(_ v: Kante_V1_Vehicle, isRidden: Bool = false) -> VehicleHop {
        guard mode == .rail, !isRidden else { return self }
        let by = VehicleMake.longDistance.contains(v.line.category) ? Self.long : Self.regional,
            seen = v.liveInfo.hasObservedSeq ? Int(v.liveInfo.observedSeq) : -1, kind = v.liveInfo.observedKind
        // (an engine that lets it leave some time after its timetabled one tells the forecast: that is what it is reckoned from, and what the engine has moved is not moved again)
        func left(_ dep: Double, _ forecast: Double?) -> Double {
            max(dep, (forecast ?? dep) + by.dep)
        }
        func moved(_ dep: Double, _ arr: Double, _ forecast: Double?, isLeft: Bool) -> (Double, Double) {
            let d = isLeft ? dep : left(dep, forecast)
            // (what a short one leaves later it arrives later, by a little less: before it leaves again)
            return (d, max(arr + by.arr, d + (arr - dep) * Self.shorter, d + 1))
        }
        var out = self
        out.isLikely = true
        let forecast = v.hasForecastDep ? Double(v.forecastDep) : nil
        if standing { out.dep = left(dep, forecast) } else if seen < nextSeq {
            // (the numbers of the stops may have gaps where one is left out: the engine says whether the one it comes from is measured)
            (out.dep, out.arr) = moved(
                dep,
                arr,
                forecast,
                isLeft: v.basis == .observedStop || seen == nextSeq - 1 && (kind == .dep || kind == .arrAndDep)
            )
            // (that was only by the times)
            out.frac = nil
        }
        if let o = onward { (out.onward!.dep, out.onward!.arr) = moved(
            o.dep,
            o.arr,
            v.onward.hasForecastDep ? Double(v.onward.forecastDep) : nil,
            isLeft: false
        ) }
        return out
    }
}
