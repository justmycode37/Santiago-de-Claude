//! Journeys through a station (`Query::via`), in stages: a search to the via's stops, and from each arrival there a
//! search on (through the vias after it), the two joined into one journey.
//!
//! - **stay 0**: the search on starts in the vehicle just arrived on, at the via (an on-board start): it stays seated
//!   through the via, and into the trips the vehicle goes on as, or gets off there and changes with the margin.
//! - **stay > 0**: it starts at the arrival stop, and at the stops a footpath away, each after the stay or the walk
//!   and margin, whichever is longer.

use crate::plan::{finalize, plan, walk_speed};
use crate::{Journey, Leg, Onboard, Query, Router, Via, MAX_RIDES};
use kante_core::time::Secs;
use kante_core::{walk_secs, StopIdx, TripIdx, NONE};
use rustc_hash::FxHashMap;

pub(crate) fn through(rt: &Router, q: &Query, v: &Via, rest: &[Via]) -> Vec<Journey> {
    let max_transfers = q.max_transfers.min(MAX_RIDES as u8 - 1);
    let to_via: Vec<(StopIdx, Secs)> = v.stops.iter().map(|&s| (s, 0)).collect();
    // shortcut: only the best arrivals at the via are gone on from, so with stay 0 a slower vehicle into it that goes
    // on seated loses to a faster one, and a change is shown instead; upgrade to labels before / after the via in the
    // search itself (two-state RAPTOR) when that is seen.
    let first = plan(rt, &Query { egress: &to_via, via: &[], max_transfers, ..*q });
    let margin = q.transfer_margin.max(0);
    let speed = walk_speed(q);
    let fp = (q.footpaths.off.len() == rt.tt.stops.len() + 1).then_some(q.footpaths);
    // (the searches on, by where and when they start, the vehicle sat in and the rides left: arrivals that several
    // journeys share are gone on from once)
    let mut on: FxHashMap<(StopIdx, Secs, TripIdx, u8), Vec<Journey>> = FxHashMap::default();
    let mut out = Vec::new();
    for a in &first {
        let (Some(&Leg::Egress { from: stop, .. }), Some(&Leg::Ride { trip, date, to_pos, arr, .. })) = (a.legs.last(), a.legs.iter().rev().nth(1)) else {
            continue;
        };
        // (with stay 0 the vehicle sat in is one of the rides already)
        let Some(left) = max_transfers.checked_sub(a.transfers + (v.stay > 0) as u8) else { continue };
        let next = on.entry((stop, arr, if v.stay == 0 { trip } else { NONE }, left)).or_insert_with(|| {
            let base = Query { from: arr, window: 0, access: &[], access_late: &[], onboard: None, via: rest, max_transfers: left, ..*q };
            if v.stay == 0 {
                return plan(rt, &Query { onboard: Some(Onboard { trip, date, next_pos: to_pos }), ..base });
            }
            let mut access = vec![(stop, v.stay.max(margin))];
            for (to, var_m, fix_s) in fp.into_iter().flat_map(|fp| fp.from(stop)) {
                let w = walk_secs(var_m as f32, fix_s as f32, speed).ceil() as Secs;
                if to != stop && w <= q.max_walk {
                    access.push((to, v.stay.max(w + margin)));
                }
            }
            plan(rt, &Query { access: &access, ..base })
        });
        for b in next.iter() {
            let mut legs = a.legs[..a.legs.len() - 1].to_vec();
            let mut tail = b.legs.iter();
            match tail.next() {
                // the vehicle sat in: ridden on past the via (one ride with the one into it), or left there
                Some(&Leg::Ride { from_pos, to_pos: on_to, arr: on_arr, .. }) if v.stay == 0 => {
                    if let (true, Some(Leg::Ride { to_pos, arr, .. })) = (on_to > from_pos, legs.last_mut()) {
                        (*to_pos, *arr) = (on_to, on_arr);
                    }
                }
                // the stay: a change from the arrival stop to the one boarded at
                Some(&Leg::Access { to, .. }) => {
                    let (var_m, fix_s, walk) = match (to == stop, fp.and_then(|fp| fp.get(stop, to))) {
                        (true, _) => (0, 0, 0),
                        (false, Some((m, f))) => (m, f, walk_secs(m as f32, f as f32, speed).ceil() as Secs),
                        (false, None) => continue,
                    };
                    legs.push(Leg::Transfer { from: stop, to, dep: arr, arr: arr + walk, var_m, fix_s });
                }
                _ => continue,
            }
            legs.extend(tail.copied());
            let rides = legs.iter().filter(|l| matches!(l, Leg::Ride { stay_seated: false, .. })).count();
            out.push(Journey { dep: a.dep, arr: b.arr, transfers: rides.saturating_sub(1) as u8, legs });
        }
    }
    finalize(out)
}
