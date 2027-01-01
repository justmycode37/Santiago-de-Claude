//! Camera-based vehicle identification.

use crate::liveapi::{self, norm, DueQuery, Run};
use crate::state::App;
use crate::{pb, wire};
use kante_core::{
    geo::{BBox, LatLon},
    *,
};
use std::collections::HashMap;

pub const MATCH_MIN: f32 = 0.6;
pub const MATCH_MARGIN: f32 = 0.15;
pub const TEXT_AGAINST: f32 = 0.45;

pub struct IdentifyQuery {
    pub pos: LatLon,
    pub t: i64,
    pub line: String,
    pub headsign: String,
    pub bearing: Option<f32>,
    pub radius: f32,
    pub stops: Option<Vec<StopIdx>>,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum LineEvidence {
    Exact,
    Confusable,
    Unseen,
    Contradicted,
}

fn confusion_key(s: &str) -> String {
    norm(s)
        .chars()
        .map(|c| match c {
            'o' => '0',
            'i' | 'l' => '1',
            's' => '5',
            'b' => '8',
            'z' => '2',
            'g' => '6',
            c => c,
        })
        .collect()
}

pub fn line_evidence(read: &str, name: &str, category: &str) -> LineEvidence {
    let r = norm(read);
    if r.is_empty() {
        return LineEvidence::Unseen;
    }
    let forms = [norm(name), norm(&format!("{category}{name}"))];
    if forms.iter().any(|f| !f.is_empty() && *f == r)
        || (r.chars().all(|c| c.is_ascii_digit())
            && forms.iter().any(|f| f.trim_start_matches(|c: char| c.is_alphabetic()) == r))
    {
        return LineEvidence::Exact;
    }
    let rk = confusion_key(read);
    if forms.iter().any(|f| !f.is_empty() && confusion_key(f) == rk) {
        LineEvidence::Confusable
    } else {
        LineEvidence::Contradicted
    }
}

fn fold(w: &str) -> String {
    w.to_lowercase()
        .chars()
        .map(|c| match c {
            'ä' | 'à' | 'â' | 'á' => 'a',
            'ö' | 'ô' | 'ó' | '0' => 'o',
            'ü' | 'ù' | 'û' | 'ú' => 'u',
            'é' | 'è' | 'ê' | 'ë' => 'e',
            'ï' | 'î' | 'í' | '1' => 'i',
            'ç' => 'c',
            '5' => 's',
            '8' => 'b',
            c => c,
        })
        .collect()
}
fn words(s: &str) -> Vec<String> {
    s.split(|c: char| !c.is_alphanumeric()).filter(|w| !w.is_empty()).map(fold).collect()
}

fn similar(a: &str, b: &str) -> f32 {
    let (a, b): (Vec<char>, Vec<char>) = (a.chars().collect(), b.chars().collect());
    if a.is_empty() || b.is_empty() {
        return 0.0;
    }
    let mut prev: Vec<usize> = (0..=b.len()).collect();
    for (i, ca) in a.iter().enumerate() {
        let mut cur = vec![i + 1; b.len() + 1];
        for (j, cb) in b.iter().enumerate() {
            cur[j + 1] = (prev[j] + (ca != cb) as usize).min(prev[j + 1] + 1).min(cur[j] + 1);
        }
        prev = cur;
    }
    1.0 - prev[b.len()] as f32 / a.len().max(b.len()) as f32
}

pub fn text_fit(read: &str, name: &str) -> f32 {
    let (r, n) = (words(read), words(name));
    if r.is_empty() || n.is_empty() {
        return 0.0;
    }
    let best = |w: &String, among: &[String]| among.iter().map(|x| similar(w, x)).fold(0.0f32, f32::max);
    let read_fit = r.iter().map(|w| best(w, &n)).sum::<f32>() / r.len() as f32;
    let name_cover = n.iter().map(|w| best(w, &r)).filter(|&s| s >= 0.75).count() as f32 / n.len() as f32;
    0.7 * read_fit + 0.3 * name_cover
}

pub fn angle_diff(a: f32, b: f32) -> f32 {
    let d = (a - b).rem_euclid(360.0);
    if d > 180.0 {
        360.0 - d
    } else {
        d
    }
}

#[derive(Clone, Debug)]
pub struct Evidence {
    pub line: LineEvidence,
    pub text: Option<f32>,
    pub distance_m: f32,
    pub time_off_s: i64,
    pub bearing_diff: Option<f32>,
}

impl Evidence {
    pub fn score(&self, radius: f32) -> Option<f32> {
        if self.line == LineEvidence::Contradicted || self.bearing_diff.is_some_and(|d| d > 120.0) {
            return None;
        }
        let line = match self.line {
            LineEvidence::Exact => 1.0,
            LineEvidence::Confusable => 0.75,
            _ => 0.35,
        };
        let text = self.text.map(|t| ((t - 0.3) / 0.6).clamp(0.0, 1.0)).unwrap_or(0.35);
        let place = (-(self.distance_m / radius.max(50.0))).exp() * (-(self.time_off_s.abs() as f32) / 120.0).exp();
        let bearing = self.bearing_diff.map(|d| 1.0 - (d / 120.0).clamp(0.0, 1.0)).unwrap_or(0.5);
        let s = 0.35 * line + 0.3 * text + 0.25 * place + 0.1 * bearing;
        Some(if self.text.is_some_and(|t| t < TEXT_AGAINST) { s.min(MATCH_MIN - 0.05) } else { s })
    }
}

pub fn admit_moving(d: f32, radius: f32, quay_named: bool) -> bool {
    !quay_named && d <= radius
}

struct Cand {
    trip_id: String,
    service_date: String,
    line: Option<pb::Line>,
    headsign: String,
    seq: u32,
    quay_id: Option<String>,
    ev: Evidence,
    live_info: Option<pb::LiveInfo>,
    extra: bool,
    cancelled: bool,
}

fn text_of(read: &str, headsign: &str, vias: &[String]) -> Option<f32> {
    (!words(read).is_empty()).then(|| {
        std::iter::once(headsign)
            .chain(vias.iter().map(String::as_str))
            .map(|n| text_fit(read, n))
            .fold(0.0f32, f32::max)
    })
}

fn run_of(app: &App, live: Option<&dyn LiveView>, trip_id: &str, date: &str) -> Option<Run> {
    let date = time::parse_date(date)?;
    if trip_id.starts_with("extra:") {
        return live.and_then(|l| l.extra(trip_id)).map(Run::of_extra);
    }
    let trip = app.router.find_trip(trip_id)?;
    Some(Run::of_trip(app, trip, date, live.and_then(|l| l.trip(date, trip))))
}

pub fn identify(app: &App, q: &IdentifyQuery) -> pb::IdentifyResponse {
    let (tt, live_arc, mut cands) = (&app.tt, app.live_view(), HashMap::<(String, String), Cand>::new());
    let live = live_arc.as_deref();
    let mut keep = |c: Cand| {
        let key = (c.trip_id.clone(), c.service_date.clone());
        if cands.get(&key).is_none_or(|o| c.ev.score(q.radius).unwrap_or(-1.0) > o.ev.score(q.radius).unwrap_or(-1.0)) {
            cands.insert(key, c);
        }
    };
    let make_ev = |line: &Option<pb::Line>,
                   headsign: &str,
                   vias: &[String],
                   distance_m: f32,
                   time_off_s: i64,
                   travel: Option<f32>| {
        let (lname, lcat) = line.as_ref().map_or(("", ""), |l| (l.name.as_str(), l.category.as_str()));
        Evidence {
            line: line_evidence(&q.line, lname, lcat),
            text: text_of(&q.headsign, headsign, vias),
            distance_m,
            time_off_s,
            bearing_diff: q.bearing.zip(travel).map(|(a, b)| angle_diff(a, b)),
        }
    };
    let stops = q.stops.clone().unwrap_or_else(|| {
        let mut v = Vec::new();
        app.stop_grid.around(q.pos, q.radius, |s| {
            if tt.stops[s as usize].pos.dist_m(&q.pos) <= q.radius {
                v.push(s);
            }
        });
        v
    });
    if !stops.is_empty() {
        for d in
            liveapi::due_in(app, live, &DueQuery { stops, t: q.t, before: 180, after: 300, limit: 200, to: None }).due
        {
            let dist = app.stop_by_id(&d.quay_id).map(|s| tt.stops[s as usize].pos.dist_m(&q.pos)).unwrap_or(q.radius);
            let (at, gone) =
                (d.arr.or(d.dep).map(i64::from).unwrap_or(q.t), d.dep.or(d.arr).map(i64::from).unwrap_or(q.t));
            let time_off = if q.t < at {
                at - q.t
            } else if q.t > gone {
                q.t - gone
            } else {
                0
            };
            let travel = match d.state() {
                pb::DueState::Approaching => d.approach_bearing.or(d.depart_bearing),
                _ => d.depart_bearing.or(d.approach_bearing),
            };
            let ev = make_ev(&d.line, &d.headsign, &d.vias, dist, time_off, travel);
            keep(Cand {
                trip_id: d.trip_id,
                service_date: d.service_date,
                line: d.line,
                headsign: d.headsign,
                seq: d.seq,
                quay_id: Some(d.quay_id),
                ev,
                live_info: d.live_info,
                extra: d.extra,
                cancelled: d.cancelled,
            });
        }
    }
    let moving = if q.stops.is_some() {
        Vec::new()
    } else {
        liveapi::vehicles_in(app, live, &BBox::around(q.pos, q.radius), q.t).vehicles
    };
    for x in moving {
        let (Some(from), Some(to)) = (x.from, x.to) else { continue };
        let (a, b) = (from.lat_lon(), to.lat_lon());
        let d = x.point.map_or_else(|| a.lerp(&b, x.frac), pb::Coord::lat_lon).dist_m(&q.pos);
        if !admit_moving(d, q.radius, q.stops.is_some()) {
            continue;
        }
        let travel = x.heading.or_else(|| (a.dist_m(&b) > 5.0).then(|| a.bearing_deg(&b)));
        let vias = run_of(app, live, &x.trip_id, &x.service_date)
            .filter(|r| !r.calls.is_empty())
            .map(|r| {
                let next = x.next_seq as usize;
                let mut out = vec![app.stop_name(r.calls[next.min(r.calls.len() - 1)].stop).to_string()];
                out.extend(
                    r.calls[(next + 1).min(r.calls.len())..]
                        .iter()
                        .filter(|c| !c.skipped)
                        .take(4)
                        .map(|c| app.stop_name(c.stop).to_string()),
                );
                out.dedup();
                out
            })
            .unwrap_or_default();
        let ev = make_ev(&x.line, &x.headsign, &vias, d, 0, travel);
        keep(Cand {
            trip_id: x.trip_id,
            service_date: x.service_date,
            line: x.line,
            headsign: x.headsign,
            seq: x.next_seq,
            quay_id: None,
            ev,
            live_info: x.live_info,
            extra: x.extra,
            cancelled: false,
        });
    }
    let mut ranked: Vec<(f32, Cand)> =
        cands.into_values().filter(|c| !c.cancelled).filter_map(|c| c.ev.score(q.radius).map(|s| (s, c))).collect();
    // Break score ties deterministically rather than by HashMap iteration order.
    ranked.sort_by(|a, b| {
        b.0.total_cmp(&a.0)
            .then_with(|| a.1.service_date.cmp(&b.1.service_date))
            .then_with(|| a.1.trip_id.cmp(&b.1.trip_id))
    });
    let (best, second) = (ranked.first().map_or(0.0, |r| r.0), ranked.get(1).map_or(0.0, |r| r.0));
    let result = if ranked.is_empty() || best < 0.4 {
        pb::IdentifyResult::None
    } else if best >= MATCH_MIN && best - second >= MATCH_MARGIN {
        pb::IdentifyResult::Match
    } else {
        pb::IdentifyResult::Ambiguous
    };
    let candidates = ranked
        .into_iter()
        .take(5)
        .map(|(score, c)| {
            let downstream = run_of(app, live, &c.trip_id, &c.service_date)
                .map(|r| {
                    r.calls
                        .iter()
                        .enumerate()
                        .skip(c.seq as usize)
                        .filter(|(_, x)| !x.skipped)
                        .map(|(i, x)| pb::DownstreamStop {
                            seq: i as u32,
                            station: app.stop_name(x.stop).to_string(),
                            quay_id: tt.stops[x.stop as usize].gtfs_id.clone(),
                            arr: x.arr.map(wire::ts),
                        })
                        .collect()
                })
                .unwrap_or_default();
            let line_ev = match c.ev.line {
                LineEvidence::Exact => pb::LineEvidence::Exact,
                LineEvidence::Confusable => pb::LineEvidence::Confusable,
                LineEvidence::Unseen => pb::LineEvidence::Unseen,
                LineEvidence::Contradicted => pb::LineEvidence::Unspecified,
            };
            pb::IdentifyCandidate {
                trip_id: c.trip_id,
                service_date: c.service_date,
                score: (score * 1000.0).round() / 1000.0,
                line: c.line,
                headsign: c.headsign,
                seq: c.seq,
                quay_id: c.quay_id,
                downstream,
                evidence: Some(pb::IdentifyEvidence {
                    line: line_ev as i32,
                    text: c.ev.text.map(|t| (t * 100.0).round() / 100.0),
                    distance_m: c.ev.distance_m.round() as u32,
                    time_off_s: wire::secs(c.ev.time_off_s),
                    bearing_diff: c.ev.bearing_diff.map(f32::round),
                }),
                live_info: c.live_info,
                extra: c.extra,
            }
        })
        .collect();
    pb::IdentifyResponse {
        t: wire::ts(q.t),
        result: result as i32,
        confidence: (result == pb::IdentifyResult::Match).then(|| (best * 1000.0).round() / 1000.0),
        candidates,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn identify_evidence_and_scoring() {
        for (read, name, cat, exp) in [
            ("10", "10", "T", LineEvidence::Exact),
            ("S1", "S1", "S", LineEvidence::Exact),
            ("S 1", "S1", "S", LineEvidence::Exact),
            ("1", "S1", "S", LineEvidence::Exact),
            ("IC 8", "IC8", "IC", LineEvidence::Exact),
            ("1O", "10", "T", LineEvidence::Confusable),
            ("", "10", "T", LineEvidence::Unseen),
            ("12", "10", "T", LineEvidence::Contradicted),
            ("10", "S10", "S", LineEvidence::Exact),
            ("1", "10", "T", LineEvidence::Contradicted),
        ] {
            assert_eq!(line_evidence(read, name, cat), exp, "{read}/{name}");
        }
        assert!(
            text_fit("Ostermundigen Rüti", "Ostermundigen, Rüti") > 0.95
                && text_fit("Ostermundigen Rut1", "Ostermundigen, Rüti") > 0.75
        );
        assert!(
            text_fit("Bern", "Bern, Bahnhof") > 0.6
                && text_fit("Bern", "Bern, Bahnhof") < text_fit("Bern Bahnhof", "Bern, Bahnhof")
        );
        assert!(text_fit("Wabern", "Ostermundigen, Rüti") < 0.4);
        assert!(
            admit_moving(15.0, 20.0, false) && !admit_moving(150.0, 20.0, false) && !admit_moving(5.0, 120.0, true)
        );
        assert_eq!((angle_diff(10.0, 350.0), angle_diff(0.0, 180.0), angle_diff(90.0, 90.0)), (20.0, 180.0, 0.0));
        let ev = |line, text, d, b| Evidence { line, text, distance_m: d, time_off_s: 0, bearing_diff: b };
        assert!(ev(LineEvidence::Exact, Some(0.95), 20.0, Some(10.0)).score(150.0).unwrap() >= MATCH_MIN);
        assert_eq!(ev(LineEvidence::Exact, Some(0.2), 20.0, Some(170.0)).score(150.0), None);
        assert!(ev(LineEvidence::Unseen, None, 20.0, None).score(150.0).unwrap() < MATCH_MIN);
        assert_eq!(ev(LineEvidence::Contradicted, Some(1.0), 0.0, None).score(150.0), None);
        assert!(ev(LineEvidence::Exact, Some(0.16), 5.0, None).score(150.0).unwrap() < MATCH_MIN);
    }

    #[test]
    fn identify_breaks_score_ties_deterministically() {
        let d = time::date_from_ymd(2026, 12, 28).unwrap();
        let (p_a, p_b) = (LatLon::from_deg(46.949, 7.439), LatLon::from_deg(46.955, 7.450));
        let stop = |id: &str, station: StationIdx, pos: LatLon| Stop {
            gtfs_id: id.into(),
            sloid: String::new(),
            station,
            pos,
            label: "A".into(),
            sectors: String::new(),
            precision: Precision::Edge,
            compass: -1,
            access: QuayAccess::Unknown,
            modes: Mode::Bus.bit(),
        };
        let mut tt = Timetable {
            start_date: d - 1,
            n_days: 4,
            agencies: vec![Agency { gtfs_id: "1".into(), name: "A".into() }],
            lines: vec![Line {
                gtfs_route_id: "10".into(),
                name: "10".into(),
                category: "B".into(),
                mode: Mode::Bus,
                route_type: 700,
                agency: 0,
            }],
            stations: vec![
                Station {
                    gtfs_id: "stA".into(),
                    name: "A".into(),
                    pos: p_a,
                    didok: 0,
                    stops: vec![0],
                    weight: 1,
                    modes: Mode::Bus.bit(),
                },
                Station {
                    gtfs_id: "stB".into(),
                    name: "B".into(),
                    pos: p_b,
                    didok: 0,
                    stops: vec![1],
                    weight: 1,
                    modes: Mode::Bus.bit(),
                },
            ],
            stops: vec![stop("sA", 0, p_a), stop("sB", 1, p_b)],
            patterns: vec![Pattern { line: 0, stops_off: 0, n_stops: 2, trips_off: 0, n_trips: 6 }],
            pattern_stops: vec![0, 1].into(),
            pattern_flags: vec![0; 2].into(),
            strings: ["", "B", "t1", "t2", "t3", "t4", "t5", "t6"].into_iter().collect(),
            service_words: 1,
            service_bits: vec![0b10].into(),
            stop_pattern_off: vec![0, 1, 2].into(),
            stop_patterns: vec![(0, 0), (0, 1)],
            ..Timetable::default()
        };
        tt.trips = (2..8)
            .map(|gtfs_id| Trip {
                pattern: 0,
                service: 0,
                headsign: 1,
                short_name: 0,
                gtfs_id,
                sjyid: 0,
                headway_s: 0,
                flags: 0,
                pad: 0,
            })
            .collect::<Vec<_>>()
            .into();
        let dep = 8 * 3600;
        let times: Vec<time::Secs> = (0..6).flat_map(|_| [dep, dep, dep + 600, dep + 600]).collect();
        tt.set_times(&times);
        let app = App::bare(tt);
        let q = IdentifyQuery {
            pos: p_a,
            t: time::to_unix(d, dep),
            line: "10".into(),
            headsign: "B".into(),
            bearing: None,
            radius: 120.0,
            stops: Some(vec![0]),
        };
        let first: Vec<String> = identify(&app, &q).candidates.into_iter().map(|c| c.trip_id).collect();
        assert_eq!(first, ["t1", "t2", "t3", "t4", "t5"]);
        for _ in 0..30 {
            let res = identify(&app, &q);
            assert_eq!(res.result(), pb::IdentifyResult::Ambiguous);
            assert_eq!(res.candidates.into_iter().map(|c| c.trip_id).collect::<Vec<_>>(), first);
        }
    }
}
