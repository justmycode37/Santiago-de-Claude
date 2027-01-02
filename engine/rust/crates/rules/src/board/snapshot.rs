//! Widget timelines and the cold-start boards on Now use timetable seconds.
//! Phone alarm conversion and OS-specific wake limits stay at the boundary.
use serde::Deserialize;
use serde_json::{json, Value};

pub(crate) const STAYS: f64 = 30.;
const HOUR: f64 = 3600.;
pub(crate) const KEEP: f64 = 12. * HOUR;
const MAX_ENTRIES: usize = 60;
pub(crate) const MAX_NEARBY: usize = 48;

#[derive(Deserialize)]
pub struct Snapshot {
    now: f64,
    rows: Vec<Row>,
    #[serde(default)]
    unknown: bool,
    #[serde(default)]
    night: bool,
    #[serde(default)]
    fails: i64,
    #[serde(default)]
    same: i64,
}

#[derive(Deserialize)]
struct Row {
    dep: u32,
    aimed: u32,
    live: bool,
}

// A time of 09:01:01 against 09:00:59 is displayed as one minute late.
pub fn delay(dep: u32, aimed: u32) -> i64 {
    i64::from(dep / 60) - i64::from(aimed / 60)
}

fn upcoming(times: impl Iterator<Item = f64>, now: f64) -> Vec<usize> {
    let mut rows: Vec<_> = times.enumerate().filter(|(_, dep)| *dep >= now - STAYS).collect();
    rows.sort_by(|a, b| a.1.total_cmp(&b.1));
    rows.into_iter().map(|(index, _)| index).collect()
}

pub fn nearby(times: Vec<f64>, at: f64, now: f64) -> Value {
    if (now - at).abs() >= KEEP {
        return json!([]);
    }
    let mut rows = upcoming(times.into_iter(), now);
    rows.truncate(MAX_NEARBY);
    json!(rows)
}

impl Snapshot {
    fn next(&self, indices: &[usize]) -> f64 {
        if self.unknown {
            return 6. * HOUR;
        }
        if self.fails > 0 {
            return [300., 600., 1200., 1800.][self.fails.min(4) as usize - 1];
        }
        let (Some(&first), Some(&last)) = (indices.first(), indices.last()) else { return HOUR };
        let least: f64 = if indices.iter().any(|&i| self.rows[i].live) { 1200. } else { 1800. };
        let every = if self.night { HOUR } else { (least + self.same.max(0) as f64 * 600.).min(HOUR) };
        let ends = f64::from(self.rows[last].dep) - self.now + STAYS;
        let before = f64::from(self.rows[first].dep) - self.now - 1800.;
        least.max(every.min(ends)).max(before.min(3. * HOUR))
    }

    pub fn answer(self) -> Value {
        let now = self.now;
        let indices = upcoming(self.rows.iter().map(|r| r.dep.into()), now);
        let mut dates = vec![now];
        let mut last = now;
        let mut listed = 0;
        let mut rows = Vec::with_capacity(indices.len());
        let mut wake = None;
        for &index in &indices {
            let row = &self.rows[index];
            let delay = if row.live && row.aimed > 0 { delay(row.dep, row.aimed) } else { 0 };
            rows.push(json!({ "index": index, "delay": delay }));
            let gone = f64::from(row.dep) + STAYS + 1.;
            wake.get_or_insert(gone);
            if gone > last {
                if dates.len() == MAX_ENTRIES {
                    continue;
                }
                last = gone.max(last + 60.);
                dates.push(last);
            }
            listed += 1;
        }
        let keep: Vec<_> =
            self.rows.iter().enumerate().filter_map(|(i, r)| (f64::from(r.dep) < now + KEEP).then_some(i)).collect();
        json!({ "rows": rows, "wake": wake, "dates": dates, "listed": listed, "keep": keep,
            "next": now + self.next(&indices), "limit":MAX_ENTRIES })
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    fn ask(snapshot: Value) -> Value {
        let answer = crate::answer(&json!({"board":{"snapshot":snapshot}}).to_string());
        serde_json::from_str::<Value>(&answer).unwrap()["is"].take()
    }
    #[test]
    fn ordered_indices_keep_ties_and_delays_follow_displayed_minutes() {
        let q = ask(json!({"now":151.0,"rows":[
            {"dep":300,"aimed":1,"live":false},{"dep":120,"aimed":110,"live":true},
            {"dep":121,"aimed":119,"live":true},{"dep":121,"aimed":0,"live":true}
        ]}));
        assert_eq!(q["rows"], json!([{"index":2,"delay":1},{"index":3,"delay":0},{"index":0,"delay":0}]));
        assert_eq!(q["wake"], 152.);
        assert_eq!(q["dates"], json!([151., 211., 331.]));
        assert_eq!(q["next"], 1351.);
        assert_eq!(ask(json!({"now":151.1,"rows":[]}))["wake"], Value::Null);
    }
    #[test]
    fn early_live_departures_keep_their_negative_delay() {
        let q = ask(json!({"now":0.0,"rows":[
            {"dep":540*60,"aimed":542*60,"live":true},
            {"dep":119,"aimed":121,"live":true},
            {"dep":540*60,"aimed":542*60,"live":false},
            {"dep":540*60,"aimed":0,"live":true}
        ]}));
        assert_eq!(
            q["rows"],
            json!([{"index":1,"delay":-1},{"index":0,"delay":-2},{"index":2,"delay":0},{"index":3,"delay":0}])
        );
    }
    #[test]
    fn widget_timeline_always_finishes_with_an_empty_frame() {
        let rows: Vec<_> = (0..200).map(|i| json!({"dep":i*30,"aimed":0,"live":true})).collect();
        let q = ask(json!({"now":0.,"rows":rows}));
        let dates = q["dates"].as_array().unwrap();
        assert_eq!(dates.len(), MAX_ENTRIES);
        let last = dates.last().unwrap().as_f64().unwrap();
        let count = q["listed"].as_u64().unwrap() as f64;
        assert!(last >= 3500. && (count - 1.) * 30. + STAYS < last && count * 30. + STAYS >= last);
        assert_eq!(q["next"], 1200.);
        for (n, expected) in [300., 600., 1200., 1800., 1800.].into_iter().enumerate() {
            assert_eq!(ask(json!({"now":0.,"rows":[],"fails":n+1}))["next"], expected);
        }
    }
    #[test]
    fn nearby_cache_keeps_only_the_next_48_for_less_than_twelve_hours() {
        let times: Vec<_> = (0..100).rev().map(f64::from).collect();
        assert_eq!(nearby(times.clone(), 0., 31.), json!((51..99).rev().collect::<Vec<_>>()));
        assert_eq!(nearby(times, KEEP, 0.), json!([]));
    }
}
