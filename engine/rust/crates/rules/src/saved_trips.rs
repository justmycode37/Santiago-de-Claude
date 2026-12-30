//! Saved journeys. Only compact identities and times cross the door. The caller keeps the
//! original v1 records, including any platform-specific plans, cards and live data.
use kante_share::{End, Via};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};

pub(super) const LIMIT: usize = 20;
pub(super) const GRACE: f64 = 7200.0;

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum Question {
    Same([Identity; 2]),
    Over { arr: f64, now: f64 },
    Plan(Plan),
}

#[derive(Deserialize)]
pub struct Identity {
    rides: Option<String>,
    from: End,
    to: End,
    #[serde(default)]
    via: Vec<Via>,
}

fn near(a: &End, b: &End) -> bool {
    a.lat.zip(b.lat).is_some_and(|(x, y)| (x - y).abs() < 1e-4)
        && a.lon.zip(b.lon).is_some_and(|(x, y)| (x - y).abs() < 1e-4)
}

fn station(end: &End) -> Option<&str> {
    end.id.as_deref().filter(|id| id.starts_with("st:"))
}

impl Identity {
    fn same(&self, other: &Self) -> bool {
        self.rides == other.rides
            && (near(&self.from, &other.from) || station(&self.from).is_some_and(|id| Some(id) == station(&other.from)))
            && near(&self.to, &other.to)
            && self.via.len() == other.via.len()
            && self.via.iter().zip(&other.via).all(|(a, b)| {
                a.stay == b.stay
                    && match (station(&a.end), station(&b.end)) {
                        (None, None) => near(&a.end, &b.end),
                        (left, right) => left == right,
                    }
            })
    }

    fn valid(&self) -> bool {
        fn positioned(end: &End) -> bool {
            end.lat.is_some_and(|v| v.abs() <= 90.0) && end.lon.is_some_and(|v| v.abs() <= 180.0)
        }
        self.rides.as_deref().is_some_and(|s| !s.is_empty() && s.split(' ').all(|r| r.starts_with("st:")))
            && positioned(&self.from)
            && positioned(&self.to)
            && self.via.len() <= 3
            && self.via.iter().all(|v| positioned(&v.end))
            && self.via.iter().map(|v| u64::from(v.stay)).sum::<u64>() <= 43_200
    }
}

#[derive(Deserialize)]
struct Row {
    id: String,
    trip: Identity,
    dep: i64,
    arr: i64,
    t: i64,
}

impl Row {
    fn valid(&self) -> bool {
        !self.id.is_empty()
            && self.id.chars().count() <= 40
            && self.dep > 0
            && self.dep <= self.arr
            && self.arr <= i64::from(u32::MAX)
            && (1..8_640_000_000_000_000).contains(&self.t)
            && self.trip.valid()
    }
    fn expired(&self, now: Option<f64>) -> bool {
        now.is_some_and(|s| self.arr as f64 + GRACE <= s)
    }
}

#[derive(Deserialize)]
pub struct Plan {
    items: Vec<Row>,
    /// Unix seconds. Absent when working on an already selected list.
    now: Option<f64>,
    #[serde(flatten)]
    action: Action,
}

#[derive(Deserialize)]
#[serde(tag = "op", rename_all = "camelCase")]
enum Action {
    List,
    Find {
        trip: Identity,
    },
    Insert {
        item: Row,
    },
    Extend {
        id: String,
        arr: i64,
    },
    Renew {
        trip: Identity,
        replacement: Identity,
        dep: i64,
        arr: i64,
    },
    Remove {
        id: String,
    },
    /// On cold start, leave another day for a clock correction. Never compact or reorder on disk here.
    Cleanup {
        wall: f64,
    },
}

#[derive(Default, Serialize)]
struct Decision {
    /// Original indices in display order. An inserted item has index items.len().
    order: Vec<usize>,
    /// Original index for a lookup, conflicting insert, or update.
    index: Option<usize>,
    changed: bool,
}

impl Plan {
    fn decide(self) -> Decision {
        let Self { mut items, now, action } = self;
        let mut result = Decision::default();
        if let Action::Cleanup { wall } = action {
            let cutoff = now.map(|s| s.min(wall) - 86_400.0);
            result.order = (0..items.len()).filter(|&i| !items[i].expired(cutoff)).collect();
            result.changed = result.order.len() != items.len();
            return result;
        }

        // The first readable copy owns the bookmark, even when a duplicate departs earlier.
        let mut kept: Vec<usize> = Vec::new();
        for (i, row) in items.iter().enumerate() {
            if row.valid()
                && !row.expired(now)
                && !kept.iter().any(|&j| items[j].id == row.id || items[j].trip.same(&row.trip))
            {
                kept.push(i);
            }
        }
        let by_departure = |i: &usize| (items[*i].dep, items[*i].t);
        kept.sort_by_key(by_departure);
        kept.truncate(LIMIT);

        match action {
            Action::Find { trip } => {
                result.index = kept.iter().copied().find(|&i| items[i].trip.same(&trip));
            }
            Action::Insert { item } => {
                result.index = kept.iter().copied().find(|&i| items[i].id == item.id || items[i].trip.same(&item.trip));
                if result.index.is_none() && kept.len() < LIMIT && item.valid() && !item.expired(now) {
                    kept.push(items.len());
                    items.push(item);
                    result.changed = true;
                }
            }
            Action::Extend { id, arr } => {
                result.index = kept.iter().copied().find(|&i| items[i].id == id);
                result.changed = result.index.is_some_and(|i| arr > items[i].arr && arr <= i64::from(u32::MAX));
            }
            Action::Renew { trip, replacement, dep, arr } => {
                if let Some(i) = kept.iter().copied().find(|&i| items[i].trip.same(&trip)) {
                    let renewed = Row { id: items[i].id.clone(), t: items[i].t, trip: replacement, dep, arr };
                    if renewed.valid()
                        && !renewed.expired(now)
                        && !kept.iter().any(|&j| i != j && items[j].trip.same(&renewed.trip))
                    {
                        items[i] = renewed;
                        result.index = Some(i);
                        result.changed = true;
                    }
                }
            }
            Action::Remove { id } => {
                result.changed = items.iter().any(|row| row.id == id);
                kept.retain(|&i| items[i].id != id);
            }
            Action::List | Action::Cleanup { .. } => {}
        }
        if result.changed {
            kept.sort_by_key(|&i| (items[i].dep, items[i].t));
        }
        result.order = kept;
        result
    }
}

impl Question {
    pub fn answer(self) -> Value {
        match self {
            Self::Same([a, b]) => json!(a.same(&b)),
            Self::Over { arr, now } => json!(arr + GRACE <= now),
            Self::Plan(plan) => json!(plan.decide()),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn trip(n: usize) -> Value {
        json!({"rides":format!("st:{n}|11"),"from":{"id":"st:a","lat":46.0,"lon":7.0},
            "to":{"id":"st:b","lat":47.0,"lon":8.0}})
    }

    fn row(n: usize) -> Value {
        json!({"id":n.to_string(),"trip":trip(n),"dep":100+n,"arr":200+n,"t":1000+n})
    }

    fn ask(q: Value) -> Value {
        let wire = crate::answer(&json!({"saved-trips":q}).to_string());
        let response = serde_json::from_str::<Value>(&wire).unwrap();
        assert!(response["wrong"].is_null(), "{wire}");
        response["is"].clone()
    }

    fn plan(items: &[Value], mut op: Value) -> Value {
        op["items"] = json!(items);
        ask(json!({"plan":op}))
    }

    #[test]
    fn same_station_is_enough_at_the_start_but_the_destination_must_be_near() {
        let a = trip(1);
        let mut b = a.clone();
        b["from"]["lat"] = json!(46.5);
        assert_eq!(ask(json!({"same":[a,b]})), true);
        b["to"]["lat"] = json!(47.5);
        assert_eq!(ask(json!({"same":[a,b]})), false);
        b["to"]["lat"] = json!(47.00003);
        b["from"] = json!({"lat":46.00003,"lon":7.0});
        assert_eq!(ask(json!({"same":[a,b]})), true);
    }

    #[test]
    fn vias_are_ordered_and_a_pin_is_distinct_from_its_station() {
        let mut a = trip(1);
        a["via"] = json!([{"id":"st:z","lat":46.0,"lon":7.0,"stay":60},{"lat":45.0,"lon":7.0,"stay":90}]);
        let mut b = a.clone();
        b["via"][0]["lat"] = json!(46.1);
        assert_eq!(ask(json!({"same":[a,b]})), true);
        b["via"][1]["stay"] = json!(60);
        assert_eq!(ask(json!({"same":[a,b]})), false);
        b = a.clone();
        b["via"][0]["id"] = Value::Null;
        assert_eq!(ask(json!({"same":[a,b]})), false);
        b = a.clone();
        b["via"].as_array_mut().unwrap().reverse();
        assert_eq!(ask(json!({"same":[a,b]})), false);
    }

    #[test]
    fn only_current_rows_are_accepted_and_the_first_readable_copy_wins() {
        let mut legacy = row(1);
        legacy.as_object_mut().unwrap().remove("t");
        let mut copy = row(0);
        copy["trip"] = trip(1);
        let mut collision = row(2);
        collision["id"] = json!("1");
        let mut invalid = row(3);
        invalid["arr"] = json!(-1);
        let mut tied = row(4);
        tied["dep"] = json!(101);
        assert!(serde_json::from_value::<Row>(legacy).is_err());
        let mut saved = row(1);
        saved["t"] = json!(1);
        let rows = [invalid, tied, saved, copy, collision, row(3)];
        assert_eq!(plan(&rows, json!({"op":"list"}))["order"], json!([2, 1, 5]));
        assert_eq!(plan(&rows, json!({"op":"find","trip":trip(1)}))["index"], 2);
        assert_eq!(plan(&rows, json!({"op":"remove","id":"1"}))["order"], json!([1, 5]));
    }

    #[test]
    fn a_full_book_never_evicts_an_existing_save_to_make_room() {
        let rows: Vec<_> = (1..=20).map(row).collect();
        let mut insert = json!({"op":"insert","item":row(0)});
        assert_eq!(plan(&rows, insert.clone())["changed"], false);
        insert["item"] = row(1);
        assert_eq!(plan(&rows, insert)["index"], 0);
        let ok = plan(&rows, json!({"op":"insert","item":row(21),"now":7401}));
        assert_eq!(ok["changed"], true);
        assert_eq!(ok["order"], json!((1..=20).collect::<Vec<_>>()));
    }

    #[test]
    fn a_late_arrival_only_extends_an_existing_bookmark() {
        let rows = [row(1)];
        for (arr, now, changed) in
            [(201, 1, false), (300, 7401, false), (300, 7400, true), (4_294_967_296i64, 1, false)]
        {
            let q = json!({"op":"extend","arr":arr,"id":"1","now":now});
            assert_eq!(plan(&rows, q)["changed"], changed);
        }
        assert_eq!(ask(json!({"over":{"arr":201,"now":7401}})), true);
        assert_eq!(ask(json!({"over":{"arr":201,"now":7400.99}})), false);
    }

    #[test]
    fn cleanup_is_conservative_when_clocks_disagree_and_never_sorts_storage() {
        let rows = [row(3), row(1), row(2)];
        let cutoff = 7401 + 86400;
        for (now, wall) in [(cutoff - 1, cutoff), (cutoff, cutoff - 1)] {
            assert_eq!(plan(&rows, json!({"op":"cleanup","now":now,"wall":wall}))["changed"], false);
        }
        assert_eq!(plan(&rows, json!({"op":"cleanup","now":cutoff,"wall":cutoff}))["order"], json!([0, 2]));
    }

    #[test]
    fn renewal_keeps_the_original_slot_and_rejects_collisions_or_invalid_replacements() {
        let rows = [row(1), row(2)];
        let mut renewal = json!({"op":"renew","trip":trip(2),"replacement":trip(3),"dep":90,"arr":199});
        let updated = plan(&rows, renewal.clone());
        assert_eq!(updated["index"], 1);
        assert_eq!(updated["order"], json!([1, 0]));
        renewal["replacement"] = trip(1);
        assert_eq!(plan(&rows, renewal.clone())["changed"], false);
        renewal["replacement"] = trip(3);
        renewal["dep"] = json!(200);
        assert_eq!(plan(&rows, renewal)["changed"], false);
    }
}
