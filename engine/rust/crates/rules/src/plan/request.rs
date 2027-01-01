//! The engine's own question, written here. Only the fields that are needed: `engine/proto/kante/v1/engine.proto` has all of them, and a test of
//! `kante-client` compares.
use super::wire::{End, Prefer, Trip};
use base64::{prelude::BASE64_STANDARD, Engine as _};
use prost::Message;

#[derive(Clone, PartialEq, Message)]
struct Coord {
    #[prost(sfixed32, tag = "1")]
    lat_e7: i32,
    #[prost(sfixed32, tag = "2")]
    lon_e7: i32,
}
#[derive(Clone, PartialEq, Message)]
struct PlaceRef {
    #[prost(string, optional, tag = "1")]
    id: Option<String>,
    #[prost(message, optional, tag = "2")]
    pos: Option<Coord>,
    #[prost(bool, tag = "5")]
    exact: bool,
}
#[derive(Clone, PartialEq, Message)]
struct OnboardRef {
    #[prost(string, tag = "1")]
    trip_id: String,
    #[prost(string, tag = "2")]
    service_date: String,
    #[prost(uint32, optional, tag = "3")]
    next_seq: Option<u32>,
}
#[derive(Clone, PartialEq, Message)]
struct Via {
    #[prost(uint32, tag = "2")]
    stay_s: u32,
    #[prost(message, optional, tag = "3")]
    place: Option<PlaceRef>,
}
#[derive(Clone, PartialEq, Message)]
struct Wanted {
    #[prost(string, tag = "1")]
    rides: String,
}
#[derive(Clone, PartialEq, Message)]
struct Choose {
    #[prost(bool, tag = "1")]
    less_outside: bool,
    #[prost(message, optional, tag = "3")]
    wanted: Option<Wanted>,
    /// As it came.
    #[prost(bytes = "vec", optional, tag = "4")]
    shown: Option<Vec<u8>>,
    #[prost(uint32, optional, tag = "5")]
    after_seq: Option<u32>,
    #[prost(uint32, tag = "6")]
    window_s: u32,
    #[prost(bool, tag = "7")]
    less_walking: bool,
    #[prost(bool, tag = "8")]
    flatter: bool,
    #[prost(bool, tag = "9")]
    fewer_changes: bool,
    #[prost(bool, tag = "10")]
    strict_walk: bool,
}
#[derive(Clone, PartialEq, Message)]
struct PlanRequest {
    #[prost(message, optional, tag = "1")]
    from: Option<PlaceRef>,
    #[prost(message, optional, tag = "2")]
    onboard: Option<OnboardRef>,
    #[prost(message, optional, tag = "3")]
    to: Option<PlaceRef>,
    #[prost(uint32, optional, tag = "4")]
    time: Option<u32>,
    #[prost(bool, tag = "5")]
    arrive_by: bool,
    #[prost(bytes = "vec", optional, tag = "6")]
    options: Option<Vec<u8>>,
    #[prost(string, optional, tag = "7")]
    page: Option<String>,
    #[prost(message, repeated, tag = "8")]
    via: Vec<Via>,
    #[prost(message, optional, tag = "9")]
    choose: Option<Choose>,
}
#[derive(Clone, PartialEq, Message)]
struct Hills {
    #[prost(int32, tag = "5")]
    hills: i32,
}
const AVOID: i32 = 3;
const NORMAL: i32 = 2;

#[derive(Clone, PartialEq, Message)]
struct Offer {
    #[prost(string, tag = "1")]
    id: String,
}
#[derive(Clone, PartialEq, Message)]
struct Choice {
    #[prost(message, repeated, tag = "1")]
    offers: Vec<Offer>,
    #[prost(string, optional, tag = "2")]
    best: Option<String>,
    #[prost(string, optional, tag = "3")]
    wanted: Option<String>,
    #[prost(bytes = "vec", repeated, tag = "4")]
    changes: Vec<Vec<u8>>,
    #[prost(bool, tag = "5")]
    ranked: bool,
}
/// The engine's choice, as it came and what is read of it here.
#[derive(Clone, Default)]
pub(super) struct Chosen {
    bytes: Vec<u8>,
    pub offers: Vec<String>,
    pub best: Option<String>,
    pub wanted: Option<String>,
    pub changed: bool,
    pub ranked: bool,
}
impl Chosen {
    pub fn read(text: &str) -> Option<Self> {
        let bytes = BASE64_STANDARD.decode(text).ok()?;
        let c = Choice::decode(&*bytes).ok()?;
        Some(Self {
            bytes,
            offers: c.offers.into_iter().map(|o| o.id).collect(),
            best: c.best,
            wanted: c.wanted,
            changed: !c.changes.is_empty(),
            ranked: c.ranked,
        })
    }
}

fn place(end: &End, is_start: bool) -> Option<PlaceRef> {
    let pos = end.lat.zip(end.lon).filter(|(lat, lon)| lat.is_finite() && lon.is_finite());
    let e7 = |x: f64| (x * 1e7).round() as i32;
    let is_id = |s: &str| {
        s.strip_prefix("st:")
            .is_some_and(|s| !s.is_empty() && !s.contains(|c: char| c.is_whitespace() || c.is_control()))
    };
    // A trip ends at a station, wherever its platforms are, but starts at the position that was chosen. A start without one, as in a link, is
    // the station's point on the map.
    let id = end.station.clone().filter(|s| is_id(s) && !(is_start && pos.is_some()));
    (pos.is_some() || id.is_some()).then(|| PlaceRef {
        id,
        pos: pos.map(|(lat, lon)| Coord { lat_e7: e7(lat), lon_e7: e7(lon) }),
        exact: is_start && pos.is_none(),
    })
}

/// What one question has beside the trip.
pub(super) struct With<'a> {
    pub now: f64,
    pub wanted: Option<&'a str>,
    /// What they prefer counts for the wanted one's alternatives as well: they chose it for this trip.
    pub insists: bool,
    /// The longest walk is only a wish.
    pub lenient: bool,
    pub omits_via: bool,
    pub page: Option<(&'a str, Option<&'a Chosen>)>,
}
/// The question, and whether the engine has to rank for it. None: an end is no place.
pub(super) fn request(t: &Trip, w: &With) -> Option<(String, bool)> {
    let on = t.aboard.as_ref();
    let (from, onboard) = match on {
        Some(a) => {
            let next_seq = a.next_seq.filter(|_| a.next_at.is_some_and(|at| at >= w.now - 60.));
            (None, Some(OnboardRef { trip_id: a.trip.clone(), service_date: a.date.clone(), next_seq }))
        }
        None => (Some(place(t.from.as_ref()?, true)?), None),
    };
    let via = t.via.iter().filter(|_| !w.omits_via).map(|v| {
        let stay_s = v.stay_s.clamp(0, u32::MAX.into()) as u32;
        place(&v.place, false).map(|p| Via { stay_s, place: Some(p) })
    });
    let window_s = if t.time.is_some() { t.window_s } else { 0 };
    let after_seq = on.and_then(|a| a.after_seq);
    let is_plain = on.is_some() || (w.wanted.is_some() && !w.insists && window_s == 0);
    let prefer = if is_plain { Prefer::default() } else { t.prefer };
    let choose = Choose {
        less_outside: t.prefer.less_outside,
        wanted: w.wanted.map(|rides| Wanted { rides: rides.into() }),
        shown: w.page.and_then(|(_, shown)| shown).map(|c| c.bytes.clone()),
        after_seq,
        window_s,
        less_walking: prefer.less_walking,
        flatter: prefer.flatter,
        fewer_changes: prefer.fewer_changes,
        strict_walk: !is_plain && (!w.lenient || window_s > 0),
    };
    let needs_rank = window_s > 0 || prefer.less_walking || prefer.flatter || prefer.fewer_changes;
    let mut options = BASE64_STANDARD.decode(&t.options).ok()?;
    let hills = Hills::decode(&*options).ok()?.hills;
    // (a field that comes again counts)
    match (t.prefer.flatter, hills) {
        (true, _) => options.extend(Hills { hills: AVOID }.encode_to_vec()),
        (false, AVOID) => options.extend(Hills { hills: NORMAL }.encode_to_vec()),
        _ => {}
    }
    let question = PlanRequest {
        from,
        onboard,
        to: Some(place(t.to.as_ref()?, false)?),
        time: t.time,
        arrive_by: t.time.is_some() && t.arrive_by,
        options: Some(options),
        page: w.page.map(|(cursor, _)| cursor.into()),
        via: via.collect::<Option<_>>()?,
        choose: Some(choose),
    };
    Some((BASE64_STANDARD.encode(question.encode_to_vec()), needs_rank))
}

#[cfg(test)]
pub(super) mod tests {
    use super::*;

    /// The choice of an engine that offers these.
    pub fn choice(offers: &[&str], best: Option<&str>, wanted: Option<&str>, changed: bool, ranked: bool) -> String {
        let c = Choice {
            offers: offers.iter().map(|&id| Offer { id: id.into() }).collect(),
            best: best.map(Into::into),
            wanted: wanted.map(Into::into),
            changes: if changed { vec![vec![]] } else { vec![] },
            ranked,
        };
        BASE64_STANDARD.encode(c.encode_to_vec())
    }
    pub fn options(hills: i32) -> String {
        BASE64_STANDARD.encode(Hills { hills }.encode_to_vec())
    }
    /// What a question says, in words.
    pub fn read(question: &str) -> serde_json::Value {
        let q = PlanRequest::decode(&*BASE64_STANDARD.decode(question).unwrap()).unwrap();
        let place = |p: &PlaceRef| {
            let pos = p.pos.as_ref().map(|c| [c.lat_e7, c.lon_e7]);
            serde_json::json!({"id":p.id,"pos":pos,"exact":p.exact})
        };
        let c = q.choose.unwrap();
        let shown = c.shown.map(|b| Choice::decode(&*b).unwrap().offers.into_iter().map(|o| o.id).collect::<Vec<_>>());
        serde_json::json!({
            "from":q.from.as_ref().map(place), "to":q.to.as_ref().map(place), "time":q.time, "arriveBy":q.arrive_by,
            "onboard":q.onboard.map(|o| (o.trip_id, o.service_date, o.next_seq)), "page":q.page,
            "via":q.via.iter().map(|v| (place(v.place.as_ref().unwrap()), v.stay_s)).collect::<Vec<_>>(),
            "hills":Hills::decode(&*q.options.unwrap()).unwrap().hills,
            "wanted":c.wanted.map(|w| w.rides), "shown":shown, "after":c.after_seq, "window":c.window_s,
            "lessWalking":c.less_walking, "flatter":c.flatter, "fewerChanges":c.fewer_changes, "lessOutside":c.less_outside,
            "strict":c.strict_walk,
        })
    }
}
