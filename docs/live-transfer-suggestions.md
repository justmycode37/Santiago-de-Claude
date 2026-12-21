# Faster connections while following a journey

The active map checks for better connections automatically. This needs the app and engine versions that support the `PlanRequest.continuation` and `PlanResponse.current_arr` fields. Without a reliable comparison the current route stays in place.

## What the rider sees

While you're riding the S4, the map notices that a late tram makes a faster route possible. Before you reach Saalsporthalle, it shows one suggestion.

The line badges sit beside the stops where you get off and board. The walk and any tight margin sit between them. A change at the same stop with no walk shows the stop once. The arrival time and savings appear beside **Update route**.

The timetable allowed 180 seconds for a 244-second walk. An early S4 and a delayed tram widened the gap to 245 seconds, then 260. That left just 1 and 16 seconds before any extra change time.

Keep guiding along the chosen route until the rider accepts. No new mode, setting or automatic switch.

## One check in the existing live cycle

1. **Confirm the ride.** After the rider starts guidance, use fresh GPS-backed progress on the active vehicle and its stop sequence. Standing still is normal. A timetable estimate or proximity to a platform alone cannot confirm boarding.
2. **Look ahead.** Run one onboard search every 30 seconds with the existing live refresh, even if only the other tram has changed. Reaching the next stop’s 30 m radius triggers the same check once. Combine simultaneous requests. Consider every legal exit, including changing at the planned stop or staying aboard longer.
3. **Compare both routes together.** Send the remaining trip and stop references in the existing `Plan` request. Return their feasibility and exact destination ETA alongside the alternatives. Use the same live data, walking calculations, final walk, remaining via stops, stays and preferences for both. Round only for display. If the comparison can't honor those constraints, show nothing.
4. **Show one improvement.** Pick the earliest arrival, breaking ties by fewer changes. Require at least 30 seconds of savings. Wrong-vehicle and broken-connection warnings take priority.

### When the train stops

Keep the current stop eligible during a confirmed dwell. Exclude skipped or departed stops. Never credit the rider with time already spent sitting on the train.

```
ready = max(now, arrival at exit) + transfer walk + extra change time
spare = onward departure − ready
```

Check every later transfer too. With 16 seconds spare on arrival, waiting 10 seconds leaves 6. At 17 seconds the offer has expired, even without a network update.

**Advance notice.** Give 30 seconds of notice for a new suggestion, measured to the earlier of the train leaving and the last possible start of the walk. Keep an existing suggestion visible while the change remains possible. If we first learn of tram 5 on arrival with only 16 seconds left, we stay quiet. A longer stop can still allow a new suggestion.

### What can change

- **Refresh** updates the same offer in place. Only the newest request for the current journey, ride, stop sequence and preferences may publish. Clear the offer on expiry, failed refresh, stale progress, a passed exit or leaving guidance. Use the existing progress clock between refreshes.
- **Dismiss** silences that exit and onward service for this journey. Use stop sequence, trip IDs and service dates so small timing changes can't bring it back. A different connection remains eligible.
- **Update route** rechecks that exact transfer from the rider's current position. If it still qualifies, use the result for the new timeline. Otherwise keep the route and briefly explain why.

Suggestions appear only on the foreground map during active guidance. A fix older than 15 seconds, missing live vehicle data, a failed refresh or an uncertain position clears the offer. *Less outside* and journeys planned at a sender’s pace are excluded. The lock screen continues to show the selected journey.

The planner compares walking durations in engine seconds, including short final walks hidden on the timeline. A platform change that invalidates a selected walk suppresses the comparison. A remaining via and its stay still apply. When GPS shows the via is behind you, accepting the offer asks for confirmation before dropping it.

## Review decisions

**Neon 4 High and Opus 5.5 High** both preferred the existing refresh cycle. Checking only at stops sacrifices advance notice. A separate live journey API duplicates onboard planning and still leaves the app responsible for progress and dismissal.

**Neon** found that a faster route can displace the selected one from the results. It also found that rounding the final walk can distort the gain by up to 30 seconds. **Opus** proposed explicitly asking the planner to time the selected route on every comparison. I chose that single rule over using a separate app ETA when the selected route disappears.

Both reviews flagged the risk of losing suggestions when motion stops. The map uses confirmed ride progress independently of the motion detector. The engine starts a change during a dwell at the current time, and the app only prepends past calls from the cached trip.

## Verification

The [offline evals](journeys.md#faster-changes-on-the-planned-ride) include the S4, a delayed bus overtaken after boarding and randomized networks. The map test simulates an active journey with a controlled clock and engine responses. It checks dismissal, out-of-order results, stale GPS, a changed connection on tap, acceptance and expiry during a stop.
