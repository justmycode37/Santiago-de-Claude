//! Made-up rides that the iPhone's Swift went through (`tests/own`; how they are made: README.md there): the same fixes and vehicles have to come to the same here, half second by half second.
//! `OWN_GOLDEN=<folder>` goes through others.
use super::hop::{Hop, Near, Plan};
use super::tracker::{Drawn, Tracker};
use super::Fix;
use crate::geo::Place;
use serde::Deserialize;
use serde_json::Value;
use std::collections::BTreeMap;
use std::path::{Path, PathBuf};

#[derive(Deserialize)]
struct Golden {
    /// The ways of the hops, which name them by their number.
    paths: Vec<String>,
    hops: Vec<Value>,
    events: Vec<Event>,
    until: f64,
    says: Vec<Said>,
}

#[derive(Deserialize)]
#[serde(rename_all = "lowercase")]
enum What {
    /// Their names, hops, lengths, and whether they are live.
    Know(Vec<(String, usize, f64, bool)>),
    Plan(Option<Planned>),
    Fix(Row, BTreeMap<String, (i64, f64)>),
    Step(u32, Option<f64>),
    /// The steps counted there, and whether it is known that they walk.
    Walks(Option<u32>, bool),
}
#[derive(Deserialize)]
struct Event(f64, What);
/// Place, accuracy, time (ms), speed, course, speed's accuracy.
#[derive(Clone, Copy, Deserialize)]
struct Row(f64, f64, f64, f64, Option<f64>, Option<f64>, Option<f64>);

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Planned {
    id: String,
    hops: Vec<usize>,
    length: f64,
    is_live: bool,
    follows: Option<String>,
    is_sure: bool,
    from: Option<i64>,
    to: Option<i64>,
}

/// What is thought at a moment: `is` in one word that has to be the same, and the numbers, which may be off by a hair.
#[derive(Debug, Deserialize)]
struct Said {
    t: f64,
    is: String,
    #[serde(default)]
    n: Vec<f64>,
}

impl Golden {
    fn hop(&self, n: usize) -> Hop {
        let mut hop = self.hops[n].clone();
        let lay = |way: Option<&mut Value>| {
            if let Some(path) = way.and_then(|w| w.get_mut("path")).filter(|p| p.is_u64()) {
                *path = self.paths[path.as_u64().unwrap() as usize].clone().into();
            }
        };
        lay(hop.get_mut("way"));
        lay(hop.get_mut("behind"));
        lay(hop.get_mut("onward").and_then(|o| o.get_mut("way")));
        serde_json::from_value(hop).expect("a hop")
    }

    fn tell(&self, tracker: &mut Tracker, Event(t, what): &Event, dot: &mut Option<Place>) {
        match what {
            What::Know(all) => {
                let near = |(id, hop, length, is_live): &(String, usize, f64, bool)| Near {
                    id: id.clone(),
                    hop: self.hop(*hop),
                    length: *length,
                    is_live: *is_live,
                    likely: None,
                };
                tracker.know(all.iter().map(near).collect(), *t);
            }
            What::Plan(p) => tracker.plan(p.as_ref().map(|p| Plan {
                id: p.id.clone(),
                hops: p.hops.iter().map(|n| self.hop(*n)).collect(),
                length: p.length,
                is_live: p.is_live,
                follows: p.follows.clone(),
                is_sure: p.is_sure,
                from: p.from,
                to: p.to,
            })),
            What::Fix(Row(lat, lon, accuracy, time, speed, course, speed_accuracy), shown) => {
                let at = Place { lat: *lat, lon: *lon };
                let (speed, course, speed_accuracy) = (*speed, *course, *speed_accuracy);
                let fix = Fix { at, accuracy: *accuracy, time: *time, speed, course, speed_accuracy };
                tracker
                    .take(&fix, &Drawn { shown: shown.clone(), dot: *dot, stands: Some(vec![]), ..Default::default() });
                if tracker.ride.is_none() {
                    *dot = Some(at);
                }
            }
            What::Step(n, up) => tracker.step(*n, *up, *t),
            What::Walks(steps, is_proven) => {
                tracker.walks(*t, *steps, *is_proven);
            }
        }
    }

    /// The first thing that is another one, and the largest differences of the numbers.
    fn replay(&self) -> Result<[f64; 2], String> {
        let (mut tracker, mut dot, mut next, mut said) = (Tracker::default(), None, 0, 0);
        let mut most = [0.0_f64; 2];
        let mut t = self.events.first().map_or(0.0, |e| e.0).floor();
        let (mut was, mut since) = (String::new(), f64::NEG_INFINITY);
        while t < self.until {
            t += 0.5;
            while let Some(e) = self.events.get(next).filter(|e| e.0 <= t) {
                self.tell(&mut tracker, e, &mut dot);
                next += 1;
            }
            let on = tracker.show(t);
            if on.is_some() {
                dot = tracker.place(0.0).or(dot);
            }
            let is = word(&tracker, t);
            if is == was && t - since < 10.0 {
                continue;
            }
            let mut n = vec![];
            if let (Some(on), Some(r)) = (on, &tracker.ride) {
                n.extend([on.s, on.v, on.seat, r.late.unwrap_or(-9999.0), r.doubt]);
                n.extend(tracker.place(0.0).map(|p| [p.lat * 1e5, p.lon * 1e5]).into_iter().flatten());
                for x in tracker.times(t) {
                    n.extend([x.seq as f64, x.arr, x.dep.unwrap_or(0.0)]);
                }
            }
            let Some(want) = self.says.get(said) else { return Err(format!("{t}: more is said than there: {is}")) };
            if want.t != t || want.is != is || want.n.len() != n.len() {
                return Err(format!("{t}: {is} {n:?}\n    not {want:?}"));
            }
            for (k, (a, b)) in n.iter().zip(&want.n).enumerate() {
                let kind = usize::from(k > 6);
                most[kind] = most[kind].max((a - b).abs());
            }
            (was, since, said) = (is, t, said + 1);
        }
        if said < self.says.len() {
            return Err(format!("not said: {:?}", self.says[said]));
        }
        Ok(most)
    }
}

/// Which vehicle, and what is thought of it.
fn word(a: &Tracker, t: f64) -> String {
    let id = a.ride.as_ref().map_or("-", |r| &r.id);
    let flags = [
        ('t', a.trial.is_some()),
        ('s', a.is_sure(t)),
        ('l', a.is_looking()),
        ('g', a.is_going(t)),
        ('v', a.ride.as_ref().is_some_and(|r| r.is_seen(t))),
        ('u', a.is_under_way(t)),
        ('x', a.is_near_exit(t)),
        ('d', a.is_doubtful),
        ('h', a.stands(t).is_some()),
        ('b', a.is_aboard(t)),
        ('e', a.got_off_early.is_some()),
    ];
    let flags: String = flags.iter().filter(|f| f.1).map(|f| f.0).collect();
    let waits = a.ride.as_ref().and_then(|r| r.waits()).map_or(String::new(), |w| w.seq.to_string());
    let rival = a.rival.as_ref().map_or("", |r| &r.0);
    let out = a.out.map_or(String::new(), |out| serde_json::to_value(out).unwrap().as_str().unwrap().into());
    let off = a.got_off.as_ref().map_or(String::new(), |g| format!("{}@{}", g.seq, g.t.round()));
    format!("{id} {flags} w{waits} r{rival} {out} {off}")
}

fn files(folder: &Path) -> Vec<PathBuf> {
    let all = std::fs::read_dir(folder).expect("the folder of the made-up rides");
    let mut all: Vec<_> =
        all.map(|f| f.unwrap().path()).filter(|p| p.extension().is_some_and(|e| e == "json")).collect();
    all.sort();
    all
}

#[test]
fn they_come_to_the_same_as_in_swift() {
    let folder = std::env::var("OWN_GOLDEN").unwrap_or(concat!(env!("CARGO_MANIFEST_DIR"), "/tests/own").into());
    let all = files(Path::new(&folder));
    let (mut wrong, mut most, mut said) = (vec![], [0.0_f64; 2], 0);
    for file in &all {
        let name = file.file_stem().unwrap().to_string_lossy().into_owned();
        let golden: Golden = serde_json::from_slice(&std::fs::read(file).unwrap()).expect(&name);
        said += golden.says.len();
        match golden.replay() {
            Ok(m) if m[0] < 0.05 && m[1] < 0.1 => most = [most[0].max(m[0]), most[1].max(m[1])],
            Ok(m) => wrong.push(format!("{name}: numbers off by {m:?}")),
            Err(why) => wrong.push(format!("{name}: {why}")),
        }
    }
    println!("{} rides, {said} moments, {} wrong, numbers off by {most:?} at most", all.len(), wrong.len());
    assert!(all.len() > 30, "{} rides", all.len());
    assert!(wrong.is_empty(), "{} of {}:\n{}", wrong.len(), all.len(), wrong[..wrong.len().min(12)].join("\n"));
}
