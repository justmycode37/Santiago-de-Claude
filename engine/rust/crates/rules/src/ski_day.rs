//! Valley comparison and the last journey back. Times are epoch seconds.
//! The host supplies Swiss calendar boundaries, local graph measurements and timetable answers.
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};

#[derive(Deserialize)]
pub(super) struct Lift {
    name: String,
    kind: String,
    joined: bool,
    at: [f64; 2],
    length: f64,
    stop: Option<f64>,
    train: bool,
}

impl Lift {
    fn rank(&self) -> i32 {
        match self.kind.as_str() {
            "gondola" | "cable_car" | "mixed_lift" | "funicular" => 0,
            "drag_lift" | "t-bar" | "j-bar" | "platter" => 2,
            _ => 1,
        }
    }
    fn retired(&self) -> bool {
        let name = self.name.to_lowercase().replace('-', " ");
        [
            "hors service",
            "ausser betrieb",
            "außer betrieb",
            "stillgelegt",
            "ehemalig",
            "fuori servizio",
            "dismessa",
            "dismesso",
        ]
        .iter()
        .any(|s| name.contains(s))
    }
    fn distance(&self, p: [f64; 2]) -> f64 {
        ((p[0] - self.at[0]) * self.at[1].to_radians().cos()).hypot(p[1] - self.at[1]) * 111_195.
    }
}

#[derive(Deserialize, Serialize, Clone, Copy)]
pub(super) struct Reach {
    lift: usize,
    km: f64,
    down: f64,
}

#[derive(Deserialize)]
pub(super) struct Trip {
    dep: i64,
    arr: i64,
    changes: u32,
    ride: i64,
}

#[derive(Deserialize)]
pub(super) struct Offer {
    lift: usize,
    km: f64,
    trips: Vec<Trip>,
    walk: Option<i64>,
}

#[derive(Serialize)]
struct Choice {
    lift: usize,
    km: f64,
    index: Option<usize>,
    dep: i64,
    arr: i64,
    changes: u32,
    far: bool,
    shut: bool,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub(super) enum Question {
    Areas {
        text: String,
        areas: Vec<(String, String, [f64; 4])>,
        stops: Vec<(String, [f64; 2])>,
    },
    Usual {
        hour: u8,
    },
    Feet {
        lifts: Vec<Lift>,
    },
    Valleys {
        lifts: Vec<Lift>,
        reach: Vec<Reach>,
        start: [f64; 2],
    },
    Reports {
        open: Vec<Option<bool>>,
        minutes: Vec<Option<u32>>,
    },
    Compare {
        lifts: Vec<Lift>,
        offers: Vec<Offer>,
        open: Vec<Option<bool>>,
        from: i64,
        by: i64,
        longest: i64,
        soonest: bool,
    },
    Home {
        trips: Vec<Trip>,
        from: i64,
        until: i64,
        after: i64,
    },
}

fn valleys(lifts: &[Lift], mut reach: Vec<Reach>, start: [f64; 2]) -> Vec<Reach> {
    reach.retain(|r| r.lift < lifts.len() && r.km > 0.);
    let most = reach.iter().map(|r| r.km).fold(0., f64::max);
    reach.retain(|r| r.km >= most / 4.);
    if reach.iter().any(|r| r.down <= 1.5) {
        reach.retain(|r| r.down <= 1.5);
    }
    reach.sort_by(|a, b| {
        let (l, r) = (&lifts[a.lift], &lifts[b.lift]);
        (l.rank(), !l.train)
            .cmp(&(r.rank(), !r.train))
            .then_with(|| r.length.total_cmp(&l.length))
            .then(a.lift.cmp(&b.lift))
    });
    let mut out: Vec<Reach> = vec![];
    for r in reach {
        if out.iter().all(|a| lifts[a.lift].distance(lifts[r.lift].at) >= 300.) {
            out.push(r);
        }
    }
    if let Some(i) = out.iter().position(|r| lifts[r.lift].distance(start) <= 1500.) {
        if i >= 5 {
            out[4] = out[i];
        }
    }
    out.truncate(5);
    out
}

fn pick(o: Offer, from: i64, by: i64, longest: i64, soonest: bool, shut: bool) -> Option<Choice> {
    let walk = o.walk.filter(|&s| s >= 0 && (s <= longest || o.trips.is_empty())).map(|s| {
        let dep = if soonest { from } else { by.saturating_sub(s) };
        (None, dep, dep.saturating_add(s), 0, s > longest)
    });
    let (index, dep, arr, changes, far) = o
        .trips
        .iter()
        .enumerate()
        .map(|(i, t)| (Some(i), t.dep, t.arr, t.changes, false))
        .chain(walk)
        .filter(|&(_, dep, arr, _, _)| dep >= from && arr <= by && arr >= dep)
        .min_by_key(|&(_, dep, arr, _, _)| if soonest { (arr, !dep) } else { (!dep, arr) })?;
    Some(Choice { lift: o.lift, km: o.km, index, dep, arr, changes, far, shut })
}

fn rank(list: &mut [Choice], soonest: bool) {
    let time = |c: &Choice| if soonest { c.arr } else { !c.dep };
    list.sort_by_key(|c| (time(c), c.arr));
    let Some(first) = list.first() else {
        return;
    };
    let close = &list[..list.partition_point(|c| time(c) <= time(first).saturating_add(600))];
    let most = close.iter().map(|c| c.km).fold(0., f64::max);
    if let Some((i, _)) = close.iter().enumerate().min_by_key(|(_, c)| (c.km < most * 0.9, c.changes)) {
        list[..=i].rotate_right(1);
    }
}

impl Question {
    pub(super) fn answer(self) -> Value {
        match self {
            Self::Areas { text, areas, stops } => {
                // Names are accent-folded by the host's existing search. Ignore spaces and punctuation.
                let plain = |s: &str| s.chars().filter(char::is_ascii_alphanumeric).collect::<String>();
                let q = plain(&text);
                let mut named = vec![];
                let mut nearby = vec![];
                let stops: Vec<_> = stops.iter().filter(|(n, _)| q.len() >= 3 && plain(n).starts_with(&q)).collect();
                for (id, name, [west, south, east, north]) in areas {
                    let aliases = match id.as_str() {
                        "diavolezza-lagalb" => "engadin engadine engadina pontresina",
                        "corviglia-corvatsch-furtschellas" | "scuol-motta-naluns" | "st-moritz-zuoz" => {
                            "engadin engadine engadina"
                        }
                        _ => "",
                    };
                    if !q.is_empty() && (plain(&name).contains(&q) || aliases.contains(&q)) {
                        named.push(id);
                    } else if stops.iter().any(|(_, [x, y])| {
                        (west - 0.01..=east + 0.01).contains(x) && (south - 0.01..=north + 0.01).contains(y)
                    }) {
                        nearby.push(id);
                    }
                }
                named.extend(nearby);
                json!(named)
            }
            Self::Usual { hour } => json!({"days":u8::from(hour>=8),"hour":9}),
            Self::Feet { lifts } => {
                let mut feet = vec![];
                let mut retired = vec![];
                for (i, l) in lifts.iter().enumerate() {
                    if l.retired() {
                        retired.push(i);
                    } else if !l.joined && !matches!(l.kind.as_str(), "rope_tow" | "magic_carpet") {
                        feet.push(i);
                    }
                }
                let near = |i: &usize| lifts[*i].stop.is_none_or(|m| m <= 800.);
                if feet.iter().any(near) {
                    feet.retain(near);
                }
                json!({"feet":feet,"retired":retired})
            }
            Self::Valleys { lifts, reach, start } => json!(valleys(&lifts, reach, start)),
            Self::Reports { open, minutes } => json!(open
                .into_iter()
                .zip(minutes)
                .map(|(s, m)| s.filter(|_| matches!(m, Some(510..=990))))
                .collect::<Vec<_>>()),
            Self::Compare { lifts, offers, open, from, by, longest, soonest } => {
                let state = |i: usize| open.get(i).copied().flatten();
                let mut all: Vec<_> = offers
                    .into_iter()
                    .filter_map(|o| {
                        let l = lifts.get(o.lift)?;
                        let shut = state(o.lift) == Some(false)
                            && !lifts.iter().enumerate().any(|(i, x)| {
                                state(i) == Some(true) && !x.joined && x.rank() <= l.rank() && x.distance(l.at) <= 300.
                            });
                        pick(o, from, by, longest, soonest, shut)
                    })
                    .collect();
                if all.iter().any(|c| !c.far) {
                    all.retain(|c| !c.far);
                }
                all.sort_by_key(|c| c.shut);
                let first_shut = all.partition_point(|c| !c.shut);
                let (available, shut) = all.split_at_mut(first_shut);
                rank(available, soonest);
                rank(shut, soonest);
                json!(all)
            }
            Self::Home { trips, from, until, after } => {
                let duration = |t: &Trip| t.arr.saturating_sub(t.dep);
                let limit = trips.iter().map(duration).min().unwrap_or(0).saturating_add(3600);
                let last = trips
                    .iter()
                    .enumerate()
                    .filter(|(_, t)| t.dep > after && (from..until).contains(&t.ride) && duration(t) <= limit)
                    .min_by_key(|(_, t)| (!t.dep, t.changes))
                    .map(|(i, _)| i);
                json!({"index":last,"earlier":last.is_none() && trips.iter().all(|t| t.ride>=from)})
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn ask(q: Value) -> Value {
        serde_json::from_value::<Question>(q).unwrap().answer()
    }
    fn lift(i: i32) -> Value {
        json!({"name":"Gondola","kind":"gondola","joined":false,"at":[i as f64/100.,0],"length":1000,"stop":300,"train":false})
    }
    fn trip(dep: i32, arr: i32) -> Value {
        json!({"dep":dep,"arr":arr,"ride":dep,"changes":0})
    }

    #[test]
    fn inaccessible_lifts_and_downhill_starts_are_filtered_and_nearby_foot_is_kept() {
        let mut lifts: Vec<_> = (0..9).map(lift).collect();
        lifts[6]["name"] = json!("Reusch - Hors-service");
        lifts[7]["stop"] = json!(801);
        let feet = ask(json!({"feet":{"lifts":lifts}}));
        assert_eq!(feet, json!({"feet":[0,1,2,3,4,5,8],"retired":[6]}));
        let reach: Vec<_> = (0..6).chain([8]).map(|i| json!({"lift":i,"km":20,"down":if i==0 {2} else {0}})).collect();
        let v = ask(json!({"valleys":{"lifts":lifts,"reach":reach,"start":[0.08,0]}}));
        assert_eq!(v.as_array().unwrap().len(), 5);
        assert_eq!(v[0]["lift"], 1);
        assert_eq!(v[4]["lift"], 8);
    }

    #[test]
    fn more_runs_within_ten_minutes_unless_lift_shut_today() {
        let reports = |minute| ask(json!({"reports":{"open":[true,false,true],"minutes":[510,minute,990]}}));
        let mut q = json!({"compare":{"lifts":[lift(0),lift(1),lift(2)],"open":reports(509),
            "offers":[{"lift":0,"km":8,"trips":[trip(900,1300),trip(1000,1600)]},
                      {"lift":1,"km":15,"trips":[trip(300,1100)]},
                      {"lift":2,"km":99,"trips":[],"walk":1300}],
            "from":0,"by":1500,"longest":1200,"soonest":false}});
        let first = ask(q.clone());
        assert_eq!(first[0]["lift"], 1);
        assert_eq!(first.as_array().unwrap().len(), 2);
        q["compare"]["open"] = reports(510);
        let changed = ask(q);
        assert_eq!(changed[0]["dep"], 900);
        assert_eq!(changed[1]["shut"], true);
    }

    #[test]
    fn search_by_village_and_punctuation() {
        let search = |text| {
            ask(json!({"areas":{"text":text,
            "areas":[["parsenn","parsenn",[9.7,46.7,10.,47.]],["hoch","hoch-ybrig",[8.,46.,9.,47.]]],
            "stops":[["davos platz",[9.82,46.79]]]}}))
        };
        assert_eq!(search("davos"), json!(["parsenn"]));
        assert_eq!(search("hoch ybrig"), json!(["hoch"]));
        assert_eq!(search("da"), json!([]));
    }

    #[test]
    fn direct_walk_and_soonest_keep_their_actual_times() {
        let mut q = json!({"compare":{"lifts":[lift(0)],"open":[],"from":100,"by":1200,
            "longest":600,"soonest":false,"offers":[{"lift":0,"km":8,"walk":300,"trips":[trip(200,350)]}]}});
        let by = ask(q.clone());
        assert_eq!(by[0]["dep"], 900);
        assert_eq!(by[0]["arr"], 1200);
        assert!(by[0]["index"].is_null());
        q["compare"]["soonest"] = json!(true);
        assert_eq!(ask(q)[0]["index"], 0);
    }

    #[test]
    fn last_return_uses_first_boarding_and_ignores_an_overnight_wait() {
        let trips = json!([trip(1000,1500), trip(2000,7000),{"dep":3000,"ride":4000,"arr":4200,"changes":0}]);
        let home = |after| ask(json!({"home":{"trips":trips,"from":0,"until":4000,"after":after}}));
        assert_eq!(home(999)["index"], 0);
        assert!(home(1000)["index"].is_null());
    }
}
