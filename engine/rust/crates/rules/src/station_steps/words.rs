use super::*;
use places::{label, Sector};

pub(super) fn distance(m: f64, exact: bool) -> String {
    if (exact && m >= 1000.) || (!exact && round(m / 10.) >= 100.) {
        format!("{:.1} km", round(m / 100.) / 10.)
    } else {
        let unit = if exact { 1. } else { 10. };
        format!("{} m", (round(m / unit).max(1.) * unit) as i64)
    }
}

fn noun(kind: &str) -> Option<&'static str> {
    match kind {
        "stairs" => Some("the stairs"),
        "escalator" => Some("the escalator"),
        "elevator" => Some("the lift"),
        "ramp" => Some("the ramp"),
        _ => None,
    }
}

fn berth(stop: &Value) -> &'static str {
    match stop["mode"].as_str().unwrap_or_default() {
        "train" | "cable" | "cableway" | "rack" | "funicular" => "Platform",
        "boat" | "ship" => "Pier",
        _ => "Bay",
    }
}

pub(super) fn arrival(names: &Landmarks, r: &Route, same: bool) -> (String, Value) {
    let from = names.at(&r.src_cand, false);
    let to = names.at(&r.dst_cand, false);
    let mut what = "arrive";
    let mut name = String::new();
    let mut kind = "";
    let mut reference = String::new();
    let text = if r.incomplete {
        what = "incomplete";
        "As close as the route can get".into()
    } else if let Some(s) = to {
        name = label(&s["name"]);
        reference = label(&s["ref"]);
        kind = berth(s);
        let dest = if !reference.is_empty() {
            what = "berth";
            format!("{kind} {reference}")
        } else if !name.is_empty() {
            what = "name";
            name.clone()
        } else {
            "Arrive".into()
        };
        if !same {
            dest
        } else if from.is_some_and(|f| key(f) != key(s)) {
            if kind == "Platform" {
                what = "across";
                format!("{dest} is across the same platform")
            } else {
                what = "same";
                format!("{dest} is at the same stop")
            }
        } else if !reference.is_empty() {
            what = "stay";
            format!("Stay {} {} {reference}", if kind == "Platform" { "on" } else { "at" }, kind.to_lowercase())
        } else if name.is_empty() {
            what = "stop";
            "You are at the stop".into()
        } else {
            what = "at";
            format!("You are at {name}")
        }
    } else if let Some(e) = names.at(&r.dst_cand, true) {
        name = label(&e["name"]);
        let exit = if name.is_empty() { "Exit" } else { &name };
        if same {
            what = "atExit";
            format!("You are at {exit}")
        } else {
            what = "exit";
            exit.to_owned()
        }
    } else if same {
        what = "destination";
        "You are at the destination".into()
    } else {
        "Arrive".into()
    };
    (text, json!({"what":what,"name":name,"berth":kind,"ref":reference}))
}

fn sector(names: &[String]) -> (String, String) {
    let (Some(first), Some(last)) = (names.first(), names.last()) else { return Default::default() };
    if names.len() == 1 {
        (first.clone(), format!("sector {first}"))
    } else {
        (format!("{first}–{last}"), format!("sectors {first}–{last}"))
    }
}

pub(super) fn steps(names: &Landmarks, r: &Route, exact: bool, localize: bool) -> Vec<Value> {
    let still = r.segs.is_empty();
    let sectors = if r.incomplete || still { &[][..] } else { r.dst_cand.sectors.as_deref().unwrap_or_default() };
    let (short, sector) = sector(sectors);
    let from = names.at(&r.src_cand, false).map(key).unwrap_or_default();
    let to = names.at(&r.dst_cand, false).filter(|_| !r.incomplete).map(key).unwrap_or_default();
    let half = r.segs.iter().map(|s| s.len).sum::<f64>() / 2.;
    let mut acc = 0.;
    let places: Vec<_> = r
        .segs
        .iter()
        .enumerate()
        .map(|(i, s)| {
            let keys = if acc < half { [from.as_str(), to.as_str()] } else { [to.as_str(), from.as_str()] };
            acc += s.len;
            if s.kind == Walk {
                names.piece(r.pts[i], r.pts[i + 1], s, &keys)
            } else {
                Place::default()
            }
        })
        .collect();
    let runs = runs::instructions(r, &places);
    let mut steps = Vec::with_capacity(runs.len() + 1);
    let mut last = None;
    for (i, run) in runs.iter().enumerate() {
        let (a, b) = (run.a, run.b);
        let prev = i.checked_sub(1).map(|i| &runs[i]);
        let turn = runs::turn(r, prev, run);
        let segs = &r.segs[a..b];
        let (level, end) = (r.pts[a][2], r.pts[b][2]);
        let mut step = json!({"kind":run.kind,"from":a,"to":b,"level":level,"toLevel":end,"dir":run.dir,
            "len":round(run.len) as i64,"seconds":round(segs.iter().map(|s|s.time).sum()) as i64});
        if segs.iter().any(|s| s.warn) {
            step["warn"] = json!(true)
        }
        if let Some(t) = turn {
            step["turn"] = json!(t)
        }
        let action = match turn {
            Some("left") => "Turn left",
            Some("right") => "Turn right",
            Some("around") => "Turn around",
            Some("bear-left") => "Bear left",
            Some("bear-right") => "Bear right",
            _ => "",
        };
        let text = if run.kind == Walk {
            let p = runs::best(run, &r.segs, &places);
            let onward = prev.is_some_and(|p| p.kind == Walk);
            let dist = distance(run.len, exact);
            let mut text = if onward && turn == Some("straight") {
                format!("Keep straight on for {dist}")
            } else if !action.is_empty() {
                format!("{action} and walk {dist}")
            } else {
                format!("Walk {dist}")
            };
            if !p.text.is_empty() {
                step["place"] = json!(p.text);
                if last != Some(&p.text) {
                    text += &format!(" {} {}", p.prep, p.text);
                    if localize {
                        step["prep"] = json!(p.prep)
                    }
                }
            }
            if localize {
                step["distance"] = json!(dist);
                step["onward"] = json!(onward)
            }
            if i + 1 == runs.len() && !sectors.is_empty() && p.kind == "platform" && dist_xy(r.pts[a], r.pts[b]) > 12. {
                text += &format!(" to {sector}");
                if localize {
                    step["sectors"] = json!(sectors)
                }
            }
            last = Some(&p.text);
            text
        } else {
            last = None;
            let same = round(level) == round(end);
            let few = run.kind == Stairs && same && run.len < 6.;
            if few && localize {
                step["few"] = json!(true)
            }
            let object = if few { "the steps" } else { noun(step["kind"].as_str().unwrap()).unwrap() };
            let mut text = if matches!(turn, Some("left" | "right" | "around")) {
                format!("{action} and take {object}")
            } else {
                format!("Take {object}")
            };
            if let Some(dir) = run.dir {
                text += &format!(" {dir}")
            }
            if !same {
                let next = runs.get(i + 1).filter(|n| n.kind == Walk).map(|n| n.a);
                let dest = names.landing(r.pts[b], &to, next, &r.segs, &places);
                text += &format!(" to {dest}");
                step["place"] = json!(dest);
            }
            text
        };
        step["text"] = json!(text);
        steps.push(step);
    }
    let end = r.pts.len() - 1;
    let level = r.pts[end][2];
    let (mut text, arrival) = arrival(names, r, still && !r.incomplete);
    if !sectors.is_empty() {
        text += &format!(", {sector}")
    }
    let mut step = json!({"kind":"arrive","from":end,"to":end.max(1),"level":level,"toLevel":level,
        "dir":null,"len":0,"seconds":0,"text":text});
    if !short.is_empty() {
        step["sector"] = json!(short)
    }
    if localize {
        step["arrival"] = arrival;
        if !sectors.is_empty() {
            step["sectors"] = json!(sectors)
        }
    }
    steps.push(step);
    steps
}

impl Sector {
    fn distance(&self, p: Point) -> f64 {
        let Some(b) = self.b else { return dist_xy(self.a, p) };
        let (dx, dy) = (b[0] - self.a[0], b[1] - self.a[1]);
        let len = dx * dx + dy * dy;
        let t =
            if len > 1e-12 { (((p[0] - self.a[0]) * dx + (p[1] - self.a[1]) * dy) / len).clamp(0., 1.) } else { 0. };
        dist_xy([self.a[0] + t * dx, self.a[1] + t * dy, 0.], p)
    }
}

pub(super) fn assumed(model: &ways::Model, r: &Route, q: &Ask, start: bool) -> Option<Value> {
    let (end, pt) = if start { (&r.src_cand, r.pts.first()?) } else { (&r.dst_cand, r.pts.last()?) };
    if !end.on_platform || (!start && r.incomplete) || (r.segs.is_empty() && !r.incomplete) {
        return None;
    }
    let stop = model.names.stop(end)?;
    let k = key(stop);
    let nearby = || model.names.sectors.iter().filter(|s| s.key == k).map(|s| (s, s.distance(*pt)));
    let closest = |span| nearby().filter(|(s, _)| s.b.is_some() == span).min_by(|a, b| a.1.total_cmp(&b.1));
    let mut sector = closest(true).filter(|(_, d)| *d <= 30.).or_else(|| closest(false)).map(|(s, _)| s.name.clone());
    if start && sector.is_some() && q.from["stop"].is_object() {
        let from = json!({"stop":{"ref":k,"uic":q.from["stop"]["uic"]}});
        if let Some(times) = model.graph.sector_times(&from, &q.to, &q.prefs) {
            if let Some(best) = times["best"].as_str().filter(|&name| nearby().any(|(s, d)| s.name == name && d <= 25.))
            {
                sector = Some(best.to_owned())
            }
        }
    }
    let mut d = 0.;
    let mut connector = None;
    for i in 0..r.segs.len() {
        let s = &r.segs[if start { i } else { r.segs.len() - 1 - i }];
        if s.kind != Walk {
            connector = Some(match s.kind {
                Stairs => "the stairs",
                Escalator => "the escalator",
                Ramp => "the ramp",
                _ => "the lift",
            });
            break;
        }
        d += s.len;
        if d > 15. {
            break;
        }
    }
    let pre = if start { "from" } else { "to" };
    let noun = if berth(stop) == "Platform" { "platform" } else { "stop" };
    let text = match (connector, &sector) {
        (Some(c), Some(s)) => format!("{pre} {c} at sector {s}"),
        (Some(c), None) => format!("{pre} {c}"),
        (_, Some(s)) => format!("{pre} sector {s}"),
        _ if start => format!("from the end of the {noun} nearest your way"),
        _ => format!("to the end of the {noun} you reach first"),
    };
    let mut value = json!({"xy":[rd(pt[0]),rd(pt[1])],"text":text});
    if let Some(sector) = sector {
        value["sector"] = json!(sector)
    }
    Some(value)
}

fn closure(c: &Value) -> String {
    let note = c["note"].as_str().unwrap_or_default().trim();
    if !note.is_empty() {
        return if note.ends_with(['.', '?', '!']) { note.into() } else { format!("{note}.") };
    }
    let name = label(&c["name"]);
    let reference = label(&c["ref"]);
    let kind = c["kind"].as_str().unwrap_or_default();
    let what = c["what"].as_str().unwrap_or_default();
    let subject = match what {
        "stop" if reference.is_empty() => "This stop".to_owned(),
        "stop" => format!("{} {reference}", berth(c)),
        "entrance" if name.is_empty() => "This entrance".into(),
        "entrance" => format!("The entrance {name}"),
        "area" if !name.is_empty() => name,
        "area" if !reference.is_empty() => format!("Platform {reference}"),
        "area" => "Part of the station".into(),
        _ => {
            if let Some(object) = noun(kind) {
                let mut s = format!("T{}", &object[1..]);
                if !name.is_empty() {
                    s += &format!(" {name}")
                }
                if what == "edge" {
                    s += " on the way"
                }
                s
            } else if name.is_empty() {
                "A passage on the way".into()
            } else {
                name
            }
        }
    };
    let verb = if kind == "stairs" && matches!(what, "edge" | "connector") { "are" } else { "is" };
    let until = c["until"]
        .as_str()
        .and_then(|s| chrono::NaiveDate::parse_from_str(s.get(..10)?, "%Y-%m-%d").ok())
        .map(|day| day.format(", reopens on %-d %b").to_string())
        .unwrap_or_default();
    format!("{subject} {verb} closed{until}.")
}

pub(super) fn notices(r: &Route, p: &Prefs) -> (Option<String>, Vec<Value>) {
    let mut sentences = Vec::new();
    let mut said = Vec::new();
    if !r.relaxed.is_empty() {
        let (why, reason) = if p.wheelchair {
            ("wheelchair", "No wheelchair-accessible way here")
        } else if p.step_free {
            ("stepFree", "No step-free way here")
        } else {
            ("noEscalators", "No way here without escalators")
        };
        let (items, words): (Vec<_>, Vec<_>) = [
            (1, "stairs", "stairs"),
            (2, "escalator", "an escalator"),
            (4, "unsuitable", "a part marked not suitable for wheelchairs"),
            (8, "steep", "a steep slope"),
        ]
        .into_iter()
        .filter_map(|(mask, id, name)| (r.used & mask != 0).then_some((id, name)))
        .unzip();
        let what = words.join(" and ");
        sentences.push(format!("{reason}: this route has {what}."));
        said.push(json!({"kind":why,"items":items}));
    }
    if !r.closures.is_empty() {
        let start = said.len();
        for c in &r.closures {
            if c["what"] == "stop"
                && c["note"].is_null()
                && r.closures.iter().any(|a| a["what"] == "area" && label(&a["ref"]).split('/').any(|s| s == key(c)))
            {
                continue;
            }
            let text = closure(c);
            if !sentences.contains(&text) {
                sentences.push(text);
                said.push(json!({"kind":"closure","closure":c}));
                if said.len() - start == 2 {
                    break;
                }
            }
        }
        if r.incomplete {
            said.push(json!({"kind":"incomplete"}));
            sentences.push("This route goes as close as it can.".into())
        }
        if r.through {
            said.push(json!({"kind":"through"}));
            sentences.push("The way out goes through the closed part.".into())
        }
    }
    ((!sentences.is_empty()).then(|| sentences.join(" ")), said)
}
