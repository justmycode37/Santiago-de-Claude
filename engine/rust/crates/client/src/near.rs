//! The vehicles someone may be in: those around who follows a journey, and "Already on board?". Which they are is for the rules to say (`kante_rules::ride`).
//! What is asked about fixes stays on the device, like all of it.
use kante_answer::{answers, liveapi, moment::Moment, pb, App, Status};
use kante_core::LatLon;
use kante_rules::ride::{find, pick, watch::Way, Around, Call, Fix, Point, Whole};
use pb::{leg::Kind, plan_request::Start};

fn point(c: &pb::Coord) -> Point {
    [f64::from(c.lon_e7) * 1e-7, f64::from(c.lat_e7) * 1e-7]
}
/// The same for all three apps, which say it of the rides of a journey.
pub fn line_key(l: Option<&pb::Line>) -> String {
    l.map_or_else(String::new, |l| format!("{}|{}|{}", l.mode, l.category, l.name))
}
fn whole(t: &pb::Trip) -> Whole {
    let call = |c: &pb::StopCall| {
        let quay = c.quay.as_ref();
        Call {
            seq: c.seq as i32,
            arr: c.arr.map(f64::from),
            dep: c.dep.map(f64::from),
            skipped: c.skipped,
            station: quay.map(|q| q.station_id.clone()).unwrap_or_default(),
            ll: quay.and_then(|q| q.pos.as_ref()).map(point),
        }
    };
    Whole {
        key: format!("{}|{}", t.trip_id, t.service_date),
        live: [pb::LiveState::Observed, pb::LiveState::Predicted].iter().any(|&l| t.live == l as i32),
        line: line_key(t.line.as_ref()),
        cancelled: t.cancelled,
        path: t.path.clone(),
        path_at: t.path_at.clone(),
        calls: t.calls.iter().map(call).collect(),
    }
}

/// The trips to look at within so many metres, and whether there are more.
fn look(app: &App, s: &pick::Search, half: f64, t: i64) -> Result<(Vec<pb::Trip>, bool), Status> {
    let center = LatLon::from_deg(s.here[1], s.here[0]);
    let bbox = kante_core::BBox::around(center, half as f32);
    let all = liveapi::vehicles(app, &bbox, t).vehicles;
    let all: Vec<_> = all.iter().filter(|v| !v.extra && v.from.is_some() && v.to.is_some()).collect();
    fn path(w: Option<&pb::HopWay>) -> Option<&str> {
        w?.path.as_deref()
    }
    let places: Vec<_> = all
        .iter()
        .map(|v| pick::Vehicle {
            key: format!("{}|{}", v.trip_id, v.service_date),
            from: point(v.from.as_ref().unwrap()),
            to: point(v.to.as_ref().unwrap()),
            point: v.point.as_ref().map(point),
            heading: v.heading.map(f64::from),
            next: v.onward.as_ref().and_then(|o| o.to.as_ref()).map(point),
            path: path(v.way.as_ref()),
            onward: path(v.onward.as_ref().and_then(|o| o.way.as_ref())),
            behind: path(v.behind.as_ref()),
        })
        .collect();
    let (picks, crowded) = s.picks(&places);
    let trip = |i: &usize| trip(app, &all[*i].trip_id, &all[*i].service_date, t);
    let trips: Vec<_> = picks.iter().filter_map(|i| trip(i).ok()).collect();
    let crowded = crowded || trips.len() < picks.len();
    Ok((trips, crowded))
}
fn trip(app: &App, id: &str, date: &str, t: i64) -> Result<pb::Trip, Status> {
    answers::get_trip(app, pb::TripRequest { id: id.into(), date: date.into(), t: Some(t as u32) })
}
fn now(t: Option<u32>) -> i64 {
    t.map_or_else(|| Moment::now().unix(), i64::from)
}

pub fn around(app: &App, r: pb::AroundRequest) -> Result<pb::AroundResponse, Status> {
    let center = r.center.as_ref().ok_or_else(|| Status::invalid_argument("center is required"))?;
    let heading = r.heading.map(f64::from);
    let search = pick::Search { here: point(center), heading, dest: None, wide: None, limit: 6 };
    let (trips, crowded) = look(app, &search, f64::from(r.half_m.min(5000)), now(r.t))?;
    let known = Around { crowded, trips: trips.iter().map(whole).collect() };
    Ok(pb::AroundResponse { trips, known: serde_json::to_string(&known).unwrap_or_default() })
}

pub fn aboard(app: &App, r: pb::AboardRequest) -> Result<pb::AboardResponse, Status> {
    let (t, to) = (now(r.t), r.to.as_ref().map(point));
    let at = t as f64 * 1000.;
    let fix = |f: &pb::PositionFix| {
        let (speed, course) = (f.speed.map(f64::from), f.course.map(f64::from));
        Some(Fix {
            ll: point(f.pos.as_ref()?),
            t: at - f64::from(f.age_ms),
            acc: f64::from(f.accuracy_m),
            speed,
            course,
        })
    };
    let fixes: Vec<_> = r.fixes.iter().filter_map(fix).collect();
    let unplaced = pb::AboardResponse { unplaced: true, ..Default::default() };
    if !r.trip_id.is_empty() {
        let trip = trip(app, &r.trip_id, &r.service_date, t)?;
        let found = find::place(whole(&trip), fixes, at, to, r.after_seq.map(|s| s as i32));
        let Some(found) = found else {
            // (which one it is can be said all the same)
            return Ok(pb::AboardResponse {
                picks: vec![pb::AboardPick { trip: Some(trip), ..Default::default() }],
                ..unplaced
            });
        };
        return Ok(pb::AboardResponse { picks: vec![picked(trip, &found)], ..Default::default() });
    }
    let Some((search, half)) = find::search(fixes.clone(), at, to) else { return Ok(unplaced) };
    let (trips, _) = look(app, &search, half, t)?;
    let (found, walks) = find::rank(trips.iter().map(whole).collect(), fixes, at, to);
    Ok(pb::AboardResponse {
        picks: found.iter().map(|f| picked(trips[f.index].clone(), f)).collect(),
        walks,
        ..Default::default()
    })
}
fn picked(trip: pb::Trip, f: &find::Found) -> pb::AboardPick {
    let next_seq = f.next.map(|s| s as u32);
    let stop = trip.calls.iter().find(|c| Some(c.seq) == next_seq).and_then(|c| c.quay.as_ref());
    pb::AboardPick {
        last_seq: f.last as u32,
        next_seq,
        next_stop: stop.map(|q| q.station_name.clone()).unwrap_or_default(),
        metres: f.metres.map(|m| m as u32),
        bound: match f.way {
            None => pb::Bound::Unspecified,
            Some(find::Way::WithThem) => pb::Bound::WithYou,
            Some(find::Way::Same) => pb::Bound::YourWay,
            Some(find::Way::Opposite) => pb::Bound::OtherWay,
            Some(find::Way::Toward) => pb::Bound::Towards,
            Some(find::Way::Away) => pb::Bound::Away,
        }
        .into(),
        trip: Some(trip),
    }
}

/// The way on from a vehicle, for who asked from on board it and where it had been last.
pub fn onward(app: &App, r: &pb::PlanRequest, found: &pb::PlanResponse) -> Option<String> {
    let Some(Start::Onboard(on)) = &r.start else { return None };
    let after = r.choose.as_ref()?.after_seq?;
    let journey = found.journeys.first()?;
    let rides: Vec<_> =
        journey.legs.iter().filter_map(|l| if let Some(Kind::Ride(r)) = &l.kind { Some(r) } else { None }).collect();
    let place = |c: &pb::StopCall| {
        let [lon, lat] = point(c.quay.as_ref()?.pos.as_ref()?);
        Some(kante_rules::ride::Place { lat, lon })
    };
    let station = |c: &Option<pb::StopCall>| Some(c.as_ref()?.quay.as_ref()?.station_id.clone());
    let mut names: Vec<(String, String)> = vec![];
    for r in &rides {
        let to = station(&r.to).unwrap_or_default();
        match names.last_mut().filter(|_| r.stay_on_board) {
            Some(before) => before.1 = to,
            None => names.push((line_key(r.line.as_ref()), to)),
        }
    }
    let last = trip(app, &on.trip_id, &on.service_date, now(r.time)).ok();
    let way = Way {
        arrival: f64::from(journey.arr) * 1000.,
        exit: rides.first().and_then(|r| r.to.as_ref()).map(|c| c.seq as i32),
        through: rides.get(1).is_some_and(|r| r.stay_on_board),
        from: last.and_then(|t| place(t.calls.iter().find(|c| c.seq == after)?)),
        onward: rides
            .get(1)
            .map(|r| r.from.iter().chain(&r.intermediate).chain(&r.to).filter_map(place).collect())
            .unwrap_or_default(),
        rides: names,
    };
    serde_json::to_string(&way).ok()
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::traveller::town::{self, Spot, Town};

    const TRAM: &str = "T1-510";
    const DATE: &str = "2026-12-29";
    /// A minute and a half on the tram of 8:30, a fix every five seconds.
    fn on_the_tram() -> (Town, i64, Vec<pb::PositionFix>) {
        let (town, t) = (Town::new(), town::at(8, 32));
        let fix = |ago: i64| {
            let pos = Some(town::coord(town::place(town.vehicle(TRAM, (t - ago) as f64))));
            pb::PositionFix { pos, age_ms: ago as u32 * 1000, accuracy_m: 8, ..Default::default() }
        };
        let fixes = (0..=18).rev().map(|k| fix(k * 5)).collect();
        (town, t, fixes)
    }
    fn goal() -> Option<pb::Coord> {
        Some(town::coord(town::place(town::GOAL)))
    }

    #[test]
    fn the_vehicle_they_are_in_is_found_and_where_on_its_way() {
        let (e, (_, t, fixes)) = (town::engine().unwrap(), on_the_tram());
        let ask =
            |r: pb::AboardRequest| aboard(&e.app, pb::AboardRequest { t: Some(t as u32), to: goal(), ..r }).unwrap();
        let all = ask(pb::AboardRequest { fixes: fixes.clone(), ..Default::default() });
        let first = &all.picks[0];
        let trip = first.trip.as_ref().unwrap();
        assert_eq!((trip.trip_id.as_str(), first.bound(), all.walks), (TRAM, pb::Bound::WithYou, false));
        let next = trip.calls.iter().find(|c| Some(c.seq) == first.next_seq).unwrap();
        assert!(next.seq > first.last_seq && !first.next_stop.is_empty());
        assert!(i64::from(next.arr.unwrap()) >= t);
        // They say it themselves, and nobody can say where on it somebody is who is not seen.
        let this = pb::AboardRequest { trip_id: TRAM.into(), service_date: DATE.into(), ..Default::default() };
        let one = ask(pb::AboardRequest { fixes, ..this.clone() });
        assert_eq!((one.picks[0].last_seq, one.picks[0].next_seq), (first.last_seq, first.next_seq));
        let unseen = ask(this.clone());
        assert!(unseen.unplaced && unseen.picks[0].trip.is_some());
        assert!(ask(Default::default()).unplaced);
        // Picked from the list a while ago: it is not further back than it was then.
        let later = ask(pb::AboardRequest { after_seq: Some(first.last_seq), ..this });
        assert_eq!((later.picks[0].last_seq, later.picks[0].next_seq), (first.last_seq, first.next_seq));
    }

    #[test]
    fn the_way_on_is_told_in_the_words_of_the_rules() {
        let (e, t) = (town::engine().unwrap(), town::at(8, 32));
        let trip = trip(&e.app, TRAM, DATE, t).unwrap();
        let after = trip.calls.iter().rev().find(|c| c.dep.is_some_and(|d| i64::from(d) <= t)).unwrap();
        let ask = |after_seq| pb::PlanRequest {
            start: Some(Start::Onboard(pb::OnboardRef {
                trip_id: TRAM.into(),
                service_date: DATE.into(),
                next_seq: None,
            })),
            to: Some(pb::PlaceRef { pos: goal(), ..Default::default() }),
            time: Some(t as u32),
            choose: Some(pb::Choose { after_seq, ..Default::default() }),
            ..Default::default()
        };
        let plan = |r: &pb::PlanRequest| answers::Plan::asked(&e.app, r.clone()).unwrap().whole(&e.app).unwrap();
        let (r, other) = (ask(Some(after.seq)), ask(None));
        let found = plan(&r);
        let way: Way = serde_json::from_str(&onward(&e.app, &r, &found).unwrap()).unwrap();
        assert_eq!(way.arrival, f64::from(found.journeys[0].arr) * 1000.);
        assert!(way.exit > Some(after.seq as i32) && !way.through);
        let here: Spot = town::spot({
            let p = way.from.unwrap();
            [p.lat, p.lon]
        });
        let [lon, lat] = point(after.quay.as_ref().unwrap().pos.as_ref().unwrap());
        assert!(town::apart(here, town::spot([lat, lon])) < 1., "the stop it has passed");
        assert_eq!(way.rides[0].0, line_key(trip.line.as_ref()));
        assert_eq!(onward(&e.app, &other, &plan(&other)), None, "nobody rides on from there");
    }
}
