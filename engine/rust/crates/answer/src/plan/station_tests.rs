use super::*;
use crate::stations::Stations;
use pb::leg::Kind;
use std::sync::atomic::{AtomicUsize, Ordering};

pub(super) fn models() -> (Stations, Arc<AtomicUsize>) {
    let reads = Arc::new(AtomicUsize::new(0));
    let count = reads.clone();
    let dir = std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("../../../../data/stations3d");
    let stations = Stations::new(&std::fs::read_to_string(dir.join("index.js")).unwrap(), move |key| {
        count.fetch_add(1, Ordering::Relaxed);
        Ok(std::fs::read_to_string(dir.join(format!("{key}.js")))?)
    })
    .unwrap();
    (stations, reads)
}

fn noon(day: u32) -> u32 {
    time::to_unix(time::date_from_ymd(2026, 12, day).unwrap(), 43_200) as u32
}

fn track(station: u32, label: &str, lat_e7: i32, lon_e7: i32) -> pb::Quay {
    pb::Quay {
        id: format!("ch:1:sloid:{station}:1:{label}"),
        sloid: format!("ch:1:sloid:{station}:1:{label}"),
        station_id: format!("st:Parentch:1:sloid:{station}"),
        label: label.into(),
        noun: pb::QuayNoun::Track as i32,
        precision: pb::QuayPrecision::Edge as i32,
        pos: Some(pb::Coord { lat_e7, lon_e7 }),
        ..Default::default()
    }
}

fn zurich(stations: &Stations, q: pb::Quay, was: Option<String>, room: u32, published: i32) -> pb::Journey {
    let at = noon(28);
    let (dep, arr) = (at - 600, at + 1000);
    let off = pb::StopCall { seq: 1, arr: Some(at), quay: Some(q), ..Default::default() };
    let on = pb::StopCall {
        dep: Some(at + room + 60),
        quay: Some(track(3000, "14", 473791343, 85366826)),
        planned_label: was,
        ..Default::default()
    };
    let ride = |id: &str, from, to| {
        Kind::Ride(pb::RideLeg {
            trip_id: id.into(),
            service_date: "2026-12-28".into(),
            from: Some(from),
            to: Some(to),
            ..Default::default()
        })
    };
    let walk = pb::Walk { kind: pb::WalkKind::Transfer as i32, dep: at, duration_s: published, ..Default::default() };
    let legs = [
        ride("in", pb::StopCall { dep: Some(dep), ..Default::default() }, off),
        Kind::Walk(walk),
        ride("out", on, pb::StopCall { seq: 1, arr: Some(arr), ..Default::default() }),
    ]
    .map(|kind| pb::Leg { kind: Some(kind) })
    .to_vec();
    let mut said = said::say(&legs, dep, arr, &[(1, 60)]);
    let mut alerts = Vec::new();
    assess_transfers(Some(stations), &legs, &WalkProfile::normal(4.7 / 3.6), &mut said, &mut alerts, None);
    pb::Journey { dep, arr, legs, said: Some(said), alerts, ..Default::default() }
}

#[test]
fn station_transfer_late_at_a_via_keeps_the_published_allowance() {
    use kante_ways::{Change, Limits};
    let (stations, _) = models();
    let j = zurich(&stations, track(3000, "41/42", 473788266, 85387638), None, 210, 180);
    let check = |c: &pb::SaidChange| {
        let timing = |later: f64| {
            Change {
                room_s: 210. - later,
                later_s: later,
                stay_s: c.stay_s.into(),
                walk_s: c.station_walk.as_ref().unwrap().duration_s.into(),
                said: Some(Limits {
                    spare_s: c.spare_s.map(f64::from),
                    tight_over_s: c.tight_over_s.map(f64::from),
                    missed_over_s: c.missed_over_s.map(f64::from),
                }),
                ..Default::default()
            }
            .timing()
        };
        let t = timing(25.);
        assert_eq!((t.stands, t.level, t.spare), (true, "tight", -6.));
        assert!(!timing(31.).stands);
        assert_eq!(c.spare_s, Some(30));
        assert_eq!(c.station_walk.as_ref().unwrap().spare_s, 19);
    };
    check(&j.said.as_ref().unwrap().changes[0]);
    check(&said::held(&said::hold(&j), &[]).unwrap().changes[0]);
    assert!(j.alerts[0].text.contains("19 s to spare"));
}

#[test]
fn station_transfer_keeps_the_measurement_after_crossed_forecasts() {
    let (stations, _) = models();
    let j = zurich(&stations, track(3000, "41/42", 473788266, 85387638), None, 210, 180);
    let mut held = said::hold(&j);
    let Some(Kind::Ride(r)) = &j.legs[0].kind else { panic!() };
    let mut trip = pb::Trip {
        trip_id: r.trip_id.clone(),
        service_date: r.service_date.clone(),
        calls: vec![r.from.clone().unwrap(), r.to.clone().unwrap()],
        live: pb::LiveState::Predicted as i32,
        ..Default::default()
    };
    // The app echoes the trip's actual calls. Only the assessment clamps arrival to departure.
    trip.calls[0].dep = Some(noon(28) + 25);
    trip.calls[0].live = true;
    let trips = [trip];
    held.said = said::held(&held, &trips);
    let c = &held.said.as_ref().unwrap().changes[0];
    assert_eq!(c.spare_s, Some(5));
    assert_eq!(c.station_walk.as_ref().unwrap().spare_s, -6);
    assert_eq!(c.tight_over_s, Some(65));
    let Some(pb::held_leg::Kind::Ride(h)) = &mut held.legs[0].kind else { panic!() };
    h.last_dep = trips[0].calls[0].dep;
    h.last_arr = trips[0].calls[1].arr;
    assert_eq!(&said::held(&held, &trips).unwrap().changes[0], c);
    assert_eq!(&said::held(&held, &[]).unwrap().changes[0], c);
}

#[test]
fn station_transfer_refresh_keeps_the_walk_until_the_boarding_point_moves() {
    use prost::Message;
    let (stations, _) = models();
    let j = zurich(&stations, track(3000, "41/42", 473788266, 85387638), None, 180, 180);
    let held = said::hold(&j);
    let held = pb::HeldJourney::decode(held.encode_to_vec().as_slice()).unwrap();
    let mut bare = held.clone();
    bare.said.as_mut().unwrap().changes[0].station_walk = None;
    eprintln!("measured change adds {} bytes to Refresh", held.encoded_len() - bare.encoded_len());
    assert_eq!(said::held(&held, &[]), j.said);
    let Some(Kind::Ride(r)) = &j.legs[0].kind else { panic!() };
    let mut trip = pb::Trip {
        trip_id: r.trip_id.clone(),
        service_date: r.service_date.clone(),
        calls: vec![r.from.clone().unwrap(), r.to.clone().unwrap()],
        live: pb::LiveState::Predicted as i32,
        ..Default::default()
    };
    let refresh = |trip: &pb::Trip| said::held(&held, std::slice::from_ref(trip)).unwrap().changes.remove(0);
    let at = noon(28);
    trip.calls[1].live = true;
    trip.calls[1].aimed_arr = Some(at);
    trip.calls[1].arr = Some(at + 30);
    let delayed = refresh(&trip);
    assert_eq!((delayed.spare_s, delayed.level(), delayed.missed_over_s), (Some(-30), pb::ChangeLevel::Tight, None));
    assert_eq!(delayed.station_walk.unwrap().spare_s, -41);
    let mut again = held.clone();
    again.said = said::held(&held, std::slice::from_ref(&trip));
    let Some(pb::held_leg::Kind::Ride(h)) = &mut again.legs[0].kind else { panic!() };
    h.last_arr = trip.calls[1].arr;
    assert_eq!(said::held(&again, &[]), again.said);
    trip.calls[1].arr = Some(at + 60);
    let missed = said::held(&again, std::slice::from_ref(&trip)).unwrap().changes.remove(0);
    assert_eq!((missed.spare_s, missed.level()), (Some(-60), pb::ChangeLevel::Missed));
    assert_eq!(missed.station_walk.unwrap().spare_s, -71);
    // An altered sector or position invalidates the measurement even with the same platform label.
    trip.calls[1].quay.as_mut().unwrap().sectors = Some("A".into());
    assert!(refresh(&trip).station_walk.is_none());
    trip.calls[1].quay = Some(track(3000, "41/42", 473788266, 85389638));
    assert!(refresh(&trip).station_walk.is_none());
    trip.calls[1].quay = None;
    assert!(refresh(&trip).station_walk.is_none());
    let Some(Kind::Ride(out)) = &j.legs[2].kind else { panic!() };
    trip.trip_id.clone_from(&out.trip_id);
    trip.calls = vec![out.from.clone().unwrap(), out.to.clone().unwrap()];
    trip.calls[0].quay.as_mut().unwrap().id.push('B');
    assert!(refresh(&trip).station_walk.is_none());
}

#[test]
fn station_transfer_drops_an_inconsistent_echo_or_a_replaced_trip() {
    let (stations, _) = models();
    let j = zurich(&stations, track(3000, "41/42", 473788266, 85387638), None, 180, 180);
    let mut held = said::hold(&j);
    let check = |h| {
        let c = said::held(h, &[]).unwrap().changes.remove(0);
        assert_eq!((c.spare_s, c.station_walk), (Some(0), None));
    };
    let mut stale = held.clone();
    stale.said.as_mut().unwrap().changes[0].station_walk.as_mut().unwrap().duration_s = 1;
    check(&stale);
    let mut stale = held.clone();
    stale.said.as_mut().unwrap().changes[0].spare_s = Some(-11);
    check(&stale);
    let mut stale = held.clone();
    stale.said.as_mut().unwrap().changes[0].station_walk.as_mut().unwrap().station_id = "unknown".into();
    check(&stale);
    let mut stale = held.clone();
    let Some(pb::held_leg::Kind::Ride(h)) = &mut stale.legs[0].kind else { panic!() };
    h.last_arr = h.arr;
    h.arr = Some(noon(27));
    check(&stale);
    let Some(pb::held_leg::Kind::Ride(h)) = &mut held.legs[2].kind else { panic!() };
    h.trip_id = "replacement".into();
    check(&held);
}

#[test]
fn station_transfer_uses_the_current_quays_but_keeps_the_published_change() {
    let (stations, reads) = models();
    let assess = |q, was, room, published| {
        let j = zurich(&stations, q, was, room, published);
        let c = &j.said.as_ref().unwrap().changes[0];
        let spare = c.station_walk.as_ref().map(|w| w.spare_s).or(c.spare_s);
        (c.level(), spare, c.missed_over_s, j.alerts.first().map(|a| a.kind()))
    };
    let a = track(3000, "41/42", 473788266, 85387638);
    let mut unknown = a.clone();
    unknown.precision = pb::QuayPrecision::EdgeAtStation as i32;
    assert_eq!(assess(unknown, None, 180, 180).1, Some(0));
    assert_eq!(reads.load(Ordering::Relaxed), 0);
    assert_eq!(
        assess(a.clone(), None, 180, 180),
        (pb::ChangeLevel::Tight, Some(-11), None, Some(pb::AlertKind::TightChange))
    );
    assert_eq!(
        assess(a.clone(), Some("13".into()), 180, 180),
        (pb::ChangeLevel::Missed, Some(-11), Some(180), Some(pb::AlertKind::MissedConnection))
    );
    assert_eq!(assess(track(3000, "41/14", 473788266, 85387638), None, 180, 180).1, Some(0));
    assert_eq!(assess(track(3000, "41", 473780000, 85375000), None, 180, 180).1, Some(0));
    // More than a minute short by the model still stands with the walk offered.
    assert_eq!(
        assess(a.clone(), None, 100, 100),
        (pb::ChangeLevel::Tight, Some(-91), None, Some(pb::AlertKind::TightChange))
    );
    // A shorter route removes both the tight verdict and its warning.
    assert_eq!(assess(a, None, 311, 300), (pb::ChangeLevel::Ok, Some(120), None, None));
    assert_eq!(reads.load(Ordering::Relaxed), 1);
}

#[test]
fn station_transfer_cannot_use_berns_closed_track_one() {
    let (stations, _) = models();
    let memo = crate::stations::Measurements::default();
    let assess = |day| {
        let off = pb::StopCall {
            arr: Some(noon(day)),
            quay: Some(track(7000, "1", 469484680, 74381345)),
            ..Default::default()
        };
        let on = pb::StopCall {
            dep: Some(noon(day) + 600),
            quay: Some(track(7000, "10", 469490696, 74377687)),
            ..Default::default()
        };
        stations.seconds(&off, &on, &WalkProfile::normal(1.3), Some(&memo))
    };
    assert!(assess(12).is_some());
    assert!(assess(12).is_some());
    assert_eq!(memo.lock().len(), 1);
    assert!(assess(13).is_none());
    assert_eq!(memo.lock().len(), 2);
}
