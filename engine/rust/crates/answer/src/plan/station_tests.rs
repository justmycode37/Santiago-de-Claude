use super::*;
use crate::stations::Stations;
use pb::leg::Kind;
use std::sync::atomic::{AtomicUsize, Ordering};

fn models() -> (Stations, Arc<AtomicUsize>) {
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
        station_id: format!("st:Parentch:1:sloid:{station}"),
        label: label.into(),
        noun: pb::QuayNoun::Track as i32,
        precision: pb::QuayPrecision::Edge as i32,
        pos: Some(pb::Coord { lat_e7, lon_e7 }),
        ..Default::default()
    }
}

#[test]
fn station_transfer_uses_the_current_quays_but_keeps_the_published_change() {
    let (stations, reads) = models();
    let at = noon(28);
    let assess = |q: pb::Quay, was: Option<String>, room: u32, published: i32| {
        let off = pb::StopCall { arr: Some(at), quay: Some(q), ..Default::default() };
        let on = pb::StopCall {
            dep: Some(at + room + 60),
            quay: Some(track(3000, "14", 473791343, 85366826)),
            planned_label: was,
            ..Default::default()
        };
        let walk = pb::Walk { kind: pb::WalkKind::Transfer as i32, duration_s: published, ..Default::default() };
        let legs = [
            Kind::Ride(pb::RideLeg { to: Some(off), ..Default::default() }),
            Kind::Walk(walk),
            Kind::Ride(pb::RideLeg { from: Some(on), ..Default::default() }),
        ]
        .map(|kind| pb::Leg { kind: Some(kind) });
        let mut said = said::say(&legs, at, at + 1000, &[(1, 60)]);
        let mut alerts = Vec::new();
        assess_transfers(Some(&stations), &legs, &WalkProfile::normal(4.7 / 3.6), &mut said, &mut alerts);
        let c = &said.changes[0];
        (c.level(), c.spare_s, c.missed_over_s, alerts.first().map(|a| a.kind()))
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
        stations.assess(&off, &on, &WalkProfile::normal(1.3), &mut pb::SaidChange::default())
    };
    assert!(assess(12).is_some());
    assert!(assess(13).is_none());
}
