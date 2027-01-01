//! When a day is measured with the phone in a pocket, and when that ends.
use super::super::watch::{Seen, Watch};
use super::super::wire::Level;
use super::*;

fn north(m: f64) -> Ll {
    p(8., 46. + m * DEGREE)
}
fn after(minutes: f64, at: Ll) -> Fix {
    fix(at, minutes * 60.)
}
const HERE: Seen = Seen { near: Some(true), inside: false, home: false, measured: false, may_begin: true };
const RUN: Seen = Seen { measured: true, ..HERE };
const IN: Seen = Seen { inside: true, ..HERE };
const GONE: Seen = Seen { near: Some(false), ..HERE };

#[test]
fn lunch() {
    let mut w = Watch::default();
    for (seen, minutes, m, acc, level) in [
        (&RUN, 0., 0., 10., Level::Measure),
        (&HERE, 9., 0., 10., Level::Measure),
        (&HERE, 11., 100., 10., Level::Rest),
        (&HERE, 40., 400., 900., Level::Rest),
        (&HERE, 60., 400., 10., Level::Measure),
    ] {
        w.step(seen, Some(&Fix { acc, ..after(minutes, north(m)) }));
        assert_eq!(w.level, level, "{minutes}");
    }
}

#[test]
fn it_ends_by_itself_hours_after_the_last_run() {
    let mut w = Watch::default();
    for m in (0..=180).step_by(5) {
        w.step(if m == 5 { &RUN } else { &HERE }, Some(&after(f64::from(m), north(f64::from(m % 10) * 100.))));
    }
    assert_eq!(w.level, Level::Measure, "less than three hours since the run");
    w.step(&HERE, Some(&after(186., north(0.))));
    assert_eq!(w.level, Level::Off);
    w.step(&HERE, None);
    w.step(&HERE, Some(&after(190., north(900.))));
    assert_eq!(w.level, Level::Off, "until the app is opened");
    w.begin();
    w.step(&HERE, None);
    w.step(&HERE, Some(&after(300., north(0.))));
    assert_eq!(w.level, Level::Measure);
    // going about after the last run does not put off the end
    let mut w = Watch::default();
    for m in 0..180 {
        let f = Fix { height: Some(f64::from(m) * 20.), ..after(f64::from(m), north(f64::from(m) * 200.)) };
        w.step(&Seen { measured: m == 0, ..IN }, Some(&f));
    }
    w.begin();
    w.step(&HERE, Some(&after(185., north(0.))));
    assert_eq!(w.level, Level::Measure, "an hour from opening the app");
    w.step(&HERE, Some(&after(246., north(0.))));
    assert_eq!(w.level, Level::Off);
}

#[test]
fn without_a_first_run_it_ends_sooner() {
    let mut w = Watch::default();
    for m in 0..60 {
        w.step(&IN, Some(&Fix { height: Some(540.), ..after(f64::from(m), north(f64::from(m % 2) * 400.)) }));
    }
    assert_eq!(w.level, Level::Measure);
    w.step(&HERE, Some(&after(61., north(0.))));
    assert!(w.level == Level::Off && w.tired);
    w.step(&RUN, Some(&after(62., north(400.))));
    assert!(w.level == Level::Measure && !w.tired, "a run after all");
}

/// The Gornergrat railway is not among Zermatt's lifts: 50 minutes for the skis and the queue, 33 up, and a coffee.
#[test]
fn the_railway_before_the_first_run() {
    let up = |height: Option<f64>, inside: bool| {
        let mut w = Watch::default();
        for m in 0..=130 {
            let way = (f64::from(m - 50) / 33.).clamp(0., 1.);
            let f = Fix { height: height.map(|h| h + way * 1470.), ..after(f64::from(m), north(way * 8000.)) };
            w.step(&Seen { inside, ..HERE }, Some(&f));
        }
        w.level
    };
    assert_ne!(up(None, true), Level::Off, "8 km across the area");
    assert_ne!(up(Some(1620.), true), Level::Off);
    assert_eq!(up(Some(1620.), false), Level::Off, "past the area, not in it");
    let (mut steep, mut flat) = (Watch::default(), Watch::default());
    for m in 0..=100 {
        let at = |h: f64| Fix { height: Some(h), ..after(f64::from(m), north(0.)) };
        steep.step(&IN, Some(&at(if m < 50 { 1600. } else { 1800. })));
        flat.step(&IN, Some(&at(1600. + f64::from(m % 2) * 60.)));
    }
    assert!(steep.level != Level::Off && flat.level == Level::Off);
}

/// The app opened on the sofa beside a trail; and skis put on at the front door.
#[test]
fn at_home() {
    let (mut sofa, mut door, mut lunch) = (Watch::default(), Watch::default(), Watch::default());
    sofa.step(&Seen { home: true, ..HERE }, None);
    assert_eq!(sofa.left_s(), Some(1200.), "without a fix too");
    for m in 0..=70 {
        let (way, t) = ((f64::from(m - 10) / 10.).clamp(0., 1.), f64::from(m));
        sofa.step(&Seen { home: true, ..IN }, Some(&after(t, north(0.))));
        door.step(&Seen { home: way == 0., ..IN }, Some(&after(t, north(way * 1500.))));
        lunch.step(&Seen { home: true, measured: m == 0, ..IN }, Some(&after(t, north(0.))));
        assert!(m != 19 || sofa.level != Level::Off);
        assert!(m != 21 || (sofa.level == Level::Off && sofa.tired));
    }
    assert_ne!(door.level, Level::Off, "on the way: the hour runs");
    assert_ne!(lunch.level, Level::Off, "home for lunch, between two runs");
    sofa.begin();
    sofa.step(&HERE, None);
    assert_eq!(sofa.left_s(), Some(3600.), "opened elsewhere");
}

/// Moved or mobile Wi-Fi: one fix kilometres off that claims to be good.
#[test]
fn one_wrong_good_fix() {
    let mut w = Watch::default();
    w.step(&RUN, Some(&after(0., north(0.))));
    w.step(&GONE, Some(&after(5., north(9000.))));
    w.step(&GONE, Some(&after(5.5, north(9000.))));
    assert_eq!(w.level, Level::Measure);
    w.step(&HERE, Some(&after(6., north(0.))));
    w.step(&GONE, Some(&after(7., north(9000.))));
    assert_eq!(w.level, Level::Measure, "they were here in between");
    w.step(&Seen { near: None, ..HERE }, Some(&Fix { acc: 900., ..after(7.5, north(0.)) }));
    w.step(&GONE, Some(&after(8., north(9000.))));
    assert!(w.level == Level::Off && !w.tired, "they left");
    w.step(&HERE, Some(&after(500., north(0.))));
    assert_eq!(w.level, Level::Measure, "the hours away do not count");
}

#[test]
fn how_near_counts() {
    let mut w = Watch::default();
    assert_eq!((w.reach_m(900.), w.reach_m(300.)), (None, Some(1000.)), "it begins no further away");
    w.step(&Seen { may_begin: false, ..HERE }, Some(&after(0., north(0.))));
    assert_eq!(w.level, Level::Off);
    w.step(&RUN, Some(&after(1., north(0.))));
    assert_eq!((w.reach_m(900.), w.reach_m(300.)), (None, Some(2300.)));
    w.step(&Seen { may_begin: false, ..HERE }, Some(&after(2., north(0.))));
    assert_eq!(w.level, Level::Measure, "what goes on goes on");
    assert_eq!(w.left_s(), Some(10_740.));
    w.end();
    assert!(w.left_s().is_none());
}
