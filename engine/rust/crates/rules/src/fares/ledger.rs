//! The two local fare records. Only a successful decision includes writes. Hosts commit
//! them in order, keeping any unreadable original before replacing it.
use chrono::{DateTime, Datelike, Days, NaiveDate, SecondsFormat};
use kante_fares::{day, stop_key, Card, Money, Profile, Quote, Ride, Trip};
use serde::Deserialize;
use serde_json::{json, Value};

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Request {
    trips: Option<String>,
    profile: Option<String>,
    keeping: bool,
    #[serde(default)]
    tools: bool,
    #[serde(default)]
    undo: Vec<String>,
    action: Action,
}

#[derive(Deserialize)]
#[serde(tag = "op", rename_all = "camelCase", rename_all_fields = "camelCase")]
enum Action {
    Read,
    Profile {
        value: Profile,
    },
    Card {
        card: Option<Card>,
    },
    Find {
        id: String,
    },
    Confirm {
        trip: Journey,
        prices: Quote,
        #[serde(default)]
        preserve: bool,
    },
    Manual {
        from: String,
        to: String,
        date: String,
        now: i64,
        prices: Quote,
    },
    Update {
        id: String,
        prices: Quote,
    },
    Remove {
        id: String,
    },
    Restore {
        removed: String,
    },
    Clear,
    Dummy {
        on: bool,
        now: i64,
    },
}

type Leg = (String, String, String, Option<String>);

#[derive(Deserialize)]
pub struct Journey {
    from: String,
    to: String,
    departure: String,
    rides: Vec<Leg>,
    #[serde(default)]
    sections: Vec<Ride>,
}

fn iso(ms: i64) -> Option<String> {
    Some(DateTime::from_timestamp_millis(ms)?.to_rfc3339_opts(SecondsFormat::Millis, true))
}

// History accepts only station labels. Reject GPS pairs and degrees/minutes even in
// the middle of a label, including any intermediate stops that would enter the ID.
fn label(text: &str) -> Option<&str> {
    let s = text.trim();
    if s.is_empty() || s.chars().count() > 160 || s.contains('°') {
        return None;
    }
    let decimals = s
        .split(|c: char| !c.is_ascii_digit() && c != '.')
        .filter(|word| word.split_once('.').is_some_and(|(a, b)| !a.is_empty() && b.len() >= 3))
        .take(2)
        .count();
    (decimals < 2).then_some(s)
}

fn station(s: &str) -> bool {
    s.len() == 7 && s.bytes().all(|c| c.is_ascii_digit())
}

fn valid(r: &Ride) -> bool {
    station(&r.from)
        && station(&r.to)
        && r.dep > 0
        && r.arr >= r.dep
        && r.category.len() <= 32
        && !r.category.contains(['°', '.', ','])
}

pub(super) fn lookup(rides: &[Ride]) -> Option<Value> {
    if !rides.iter().all(valid) {
        return None;
    }
    let first = rides.first()?;
    let time = day::swiss_time(first.dep.checked_mul(1000)?)?;
    Some(json!({"from":first.from, "to":rides.last()?.to, "date":day::written(time.date()),
        "time":time.format("%H:%M").to_string(), "limit":"5"}))
}

impl Journey {
    pub(super) fn identify(&self) -> Option<Value> {
        let from = label(&self.from)?;
        let to = label(&self.to)?;
        let ms = day::instant(&self.departure)?;
        let departure = iso(ms)?;
        let mut parts = Vec::new();
        for (line, a, b, time) in &self.rides {
            let dep = match time {
                Some(time) => day::instant(time)?.div_euclid(1000),
                None => 0,
            };
            parts.push(format!("{},{},{},{}", label(line)?, label(a)?, label(b)?, dep));
        }
        if parts.is_empty() {
            return None;
        }
        let id = format!("{from}|{to}|{departure}|{}", parts.join(";"));
        let mut row =
            json!({"id":id, "from":from, "to":to, "departure":departure, "date":day::written(day::swiss(ms)?)});
        if !self.sections.is_empty() && self.sections.iter().all(valid) {
            row["sections"] = json!(self
                .sections
                .iter()
                .map(|s| json!({
                    "from":s.from,"to":s.to,"dep":s.dep,"arr":s.arr,"cat":s.category
                }))
                .collect::<Vec<_>>());
        }
        Some(row)
    }
}

// Convert the v1 array IDs on disk once. The input format for new trips is the same on all hosts.
fn read_trip(value: &Value) -> Option<Value> {
    let mut trip: Trip = serde_json::from_value(value.clone()).ok()?;
    if trip.id.trim().is_empty() || trip.confirmed == Some(false) || trip.date.trim().is_empty() {
        return None;
    }
    label(&trip.from)?;
    label(&trip.to)?;
    if let Ok((from, to, departure, rides)) = serde_json::from_str::<(String, String, String, Vec<Leg>)>(&trip.id) {
        let old = Journey { from, to, departure, rides, sections: vec![] }.identify()?;
        trip.id = old["id"].as_str()?.to_owned();
        if trip.departure.as_deref().is_none_or(str::is_empty) {
            trip.departure = old["departure"].as_str().map(str::to_owned);
        }
    }
    let mut row = json!({"id":trip.id,"from":trip.from,"to":trip.to,"date":trip.date,
        "fare":Money::price(trip.fare),"halfFare":Money::price(trip.half_fare)});
    if let Some(dep) = trip.departure {
        row["departure"] = json!(day::instant(&dep).and_then(iso).unwrap_or(dep));
    }
    if value["dummy"] == true {
        row["dummy"] = json!(true)
    }
    if let Some(all) = value["sections"].as_array() {
        let sections = all
            .iter()
            .map(|s| {
                let r = Ride {
                    from: s["from"].as_str()?.into(),
                    to: s["to"].as_str()?.into(),
                    dep: s["dep"].as_i64()?,
                    arr: s["arr"].as_i64()?,
                    category: s["cat"].as_str()?.into(),
                };
                valid(&r).then(|| json!({"from":r.from,"to":r.to,"dep":r.dep,"arr":r.arr,"cat":r.category}))
            })
            .collect::<Option<Vec<_>>>();
        if let Some(sections) = sections.filter(|s| !s.is_empty()) {
            row["sections"] = json!(sections)
        }
    }
    Some(row)
}

fn read_trips(raw: Option<&str>, tools: bool) -> (Vec<Value>, bool) {
    let Some(raw) = raw else { return (vec![], false) };
    let Ok(all) = serde_json::from_str::<Vec<Value>>(raw) else { return (vec![], true) };
    let mut damaged = false;
    let mut rows = Vec::new();
    for (index, mut value) in all.into_iter().enumerate() {
        // Empty IDs are distinct trips. Give each a stable handle on the next write.
        if value["id"] == "" {
            value["id"] = json!(format!("unidentified:{index}"))
        }

        if value["confirmed"] == false || (!tools && value["dummy"] == true) {
            continue;
        }
        if let Some(row) = read_trip(&value) {
            damaged |=
                ["fare", "halfFare", "departure", "sections"].iter().any(|k| !value[k].is_null() && row[k].is_null());
            rows.push(row);
        } else {
            damaged = true
        }
    }
    (rows, damaged)
}

fn read_profile(raw: Option<&str>) -> (Profile, bool) {
    let Some(raw) = raw else { return (Profile::default(), false) };
    let Ok(value) = serde_json::from_str::<Value>(raw) else { return (Profile::default(), true) };
    if !value.is_object() {
        return (Profile::default(), true);
    }
    let mut p: Profile = serde_json::from_value(value.clone()).unwrap_or_default();
    let decoded = json!(p);
    let damaged = decoded.as_object().unwrap().iter().any(|(k, v)| !value[k].is_null() && v.is_null())
        || ["full", "half"].iter().any(|k| !value["saver"][k].is_null() && decoded["saver"][k].is_null());
    p.clean();
    (p, damaged)
}

fn profile_data(p: &Profile) -> Value {
    let mut value = json!(p);
    value.as_object_mut().unwrap().retain(|_, v| !v.is_null());
    value
}

fn local(day: NaiveDate, hour: u32, minute: u32) -> Option<i64> {
    let at = day.and_hms_opt(hour, minute, 0)?;
    let utc = at.and_utc().timestamp_millis();
    [utc - 3_600_000, utc - 7_200_000].into_iter().find(|t| day::swiss_time(*t) == Some(at))
}

fn synthetic(line: &str, from: String, to: String, ms: i64) -> Option<Value> {
    let departure = iso(ms)?;
    let rides = vec![(line.into(), from.clone(), to.clone(), Some(departure.clone()))];
    Journey { from, to, departure, rides, sections: vec![] }.identify()
}

fn manual(from: String, to: String, date: String, now: i64) -> Option<Value> {
    if stop_key(&from) == stop_key(&to) {
        return None;
    }
    let date = day::read(date.trim())?;
    let ms = if date == day::swiss(now)? { now } else { local(date, 12, 0)? };
    synthetic("manual", from, to, ms)
}

fn dummy(now: i64) -> Option<Vec<Value>> {
    let today = day::swiss(now)?;
    let mut rows = vec![];
    for back in 1..=28 {
        let date = today.checked_sub_days(Days::new(back))?;
        if date.weekday().number_from_monday() > 5 {
            continue;
        }
        for (hour, from, to) in [(17, "Zürich HB", "Bern"), (7, "Bern", "Zürich HB")] {
            let mut row = synthetic("dummy", from.into(), to.into(), local(date, hour, 32)?)?;
            row["dummy"] = json!(true);
            row["fare"] = json!(56.0);
            row["halfFare"] = json!(28.0);
            rows.push(row);
        }
    }
    Some(rows)
}

fn set_prices(row: &mut Value, prices: Quote, preserve: bool) {
    for (key, price) in [("fare", prices.fare), ("halfFare", prices.half_fare)] {
        let amount = Money::price(price);
        if amount.is_some() || !preserve {
            row[key] = json!(amount)
        }
    }
}

impl Request {
    pub(super) fn apply(self) -> Value {
        let (mut rows, bad_trips) = read_trips(self.trips.as_deref(), self.tools);
        let (mut profile, bad_profile) = read_profile(self.profile.as_deref());
        let mut undo = self.undo;
        let mut removed = None;
        let mut find = None;
        let mut outcome = "saved";
        let (mut trips, mut prefs, mut clear) = (false, false, false);
        let keeping = self.keeping;
        match self.action {
            Action::Read => {}
            Action::Card { card } => {
                profile.set_card(card);
                prefs = true;
            }
            Action::Profile { value } if keeping => {
                profile = value;
                profile.clean();
                if profile.age != Some(64) {
                    profile.senior_eligibility = None
                }
                if !matches!(profile.age, Some(16..=24)) || profile.group_size.unwrap_or(1) < 2 {
                    profile.all_under25 = profile.all_under25.map(|_| false);
                }
                prefs = true;
            }
            Action::Find { id } if keeping => find = Some(id),
            Action::Confirm { trip, prices, preserve } if keeping => {
                let Some(mut row) = trip.identify() else { return Value::Null };
                if let Some(old) = rows.iter_mut().find(|r| r["id"] == row["id"]) {
                    let before = old.clone();
                    set_prices(old, prices, preserve);
                    outcome = if *old == before { "duplicate" } else { "updated" };
                    if old["sections"].is_null() && !row["sections"].is_null() {
                        old["sections"] = row["sections"].take();
                    }
                    trips = *old != before;
                } else {
                    undo.retain(|id| row["id"] != *id);
                    set_prices(&mut row, prices, false);
                    rows.insert(0, row);
                    trips = true;
                }
            }
            Action::Manual { from, to, date, now, prices } if keeping => {
                let Some(mut row) = manual(from, to, date, now) else { return Value::Null };
                if rows.iter().any(|r| r["id"] == row["id"]) {
                    outcome = "duplicate"
                } else {
                    set_prices(&mut row, prices, false);
                    rows.insert(0, row);
                    trips = true;
                }
            }
            Action::Update { id, prices } if keeping => {
                let Some(row) = rows.iter_mut().find(|r| r["id"] == id) else { return Value::Null };
                set_prices(row, prices, false);
                trips = true;
            }
            Action::Remove { id } => {
                let Some(at) = rows.iter().position(|r| r["id"] == id) else { return Value::Null };
                let token = json!([at, rows.remove(at)]).to_string();
                undo.push(id);
                removed = Some(token);
                trips = true;
            }
            Action::Restore { removed } if keeping => {
                let Ok((at, row)) = serde_json::from_str::<(usize, Value)>(&removed) else { return Value::Null };
                let Some(row) = read_trip(&row) else { return Value::Null };
                let Some(i) = undo.iter().position(|id| row["id"] == *id) else { return Value::Null };
                undo.remove(i);
                if !rows.iter().any(|r| r["id"] == row["id"]) {
                    rows.insert(at.min(rows.len()), row);
                    trips = true;
                }
            }
            Action::Clear => {
                rows.clear();
                undo.clear();
                trips = true;
                prefs = bad_profile;
                clear = true;
            }
            Action::Dummy { on, now } if self.tools => {
                rows.retain(|r| r["dummy"] != true);
                if on {
                    let Some(extra) = dummy(now) else { return Value::Null };
                    rows.extend(extra)
                }
                rows.sort_by(|a, b| b["departure"].as_str().cmp(&a["departure"].as_str()));
                trips = true;
            }
            _ => return Value::Null,
        }
        let mut writes = Vec::new();
        let data = profile_data(&profile);
        if trips {
            writes.push(json!({"target":"trips","data":(!rows.is_empty()).then(||json!(rows).to_string())}))
        }
        if prefs {
            writes.push(json!({"target":"profile","data":(data != json!({})).then(||data.to_string())}))
        }
        for row in &mut rows {
            let trip: Trip = serde_json::from_value(row.clone()).unwrap();
            let (price, estimated) = profile.history_price(&trip);
            row["price"] = json!(price);
            row["estimated"] = json!(estimated);
        }
        let found = find.and_then(|id| rows.iter().find(|r| r["id"] == id));
        let has_dummy = rows.iter().any(|r| r["dummy"] == true);
        json!({"trips":rows,"profile":data,"card":profile.card(),"outcome":outcome,"hasDummy":has_dummy,
            "found":found,"undo":undo,"removed":removed,"writes":writes,
            "damagedTrips":bad_trips,"damagedProfile":bad_profile,"clearDamage":clear})
    }
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Entry {
    saved: Option<Quote>,
    quote: Option<Quote>,
    pending: bool,
    fields: Quote,
    edited_full: bool,
    edited_half: bool,
}

impl Entry {
    pub(super) fn resolve(self) -> Value {
        let base = self.saved.or(self.quote).unwrap_or_default();
        let full = !self.edited_full && self.fields.fare.is_none();
        let half = !self.edited_half && self.fields.half_fare.is_none();
        json!({"wait":self.pending && self.saved.is_none() && (full || half),
            "fare":Money::price(if full { base.fare } else { self.fields.fare }),
            "halfFare":Money::price(if half { base.half_fare } else { self.fields.half_fare })})
    }
}
