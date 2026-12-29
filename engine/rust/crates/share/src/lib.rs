//! A trip in a link, so that nothing has to be kept on a server, in as few characters as it can be said in; and how a ride is named so that it is found again
//! after the timetable has changed. docs/shared-trips.md
use serde::{Deserialize, Serialize};

mod digits;
mod old;
mod rides;
pub mod snapshot;
pub use rides::{line_check, same_line, Ride};

use digits::{Digits, Fields};

/// Where a trip begins or ends, or what it goes by: a station, or a point on the map. What it is called the engine knows.
#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
pub struct End {
    /// Of a station: "st:…".
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub id: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub lat: Option<f64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub lon: Option<f64>,
    /// Only from a link of before December 2026.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub title: Option<String>,
}
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct Via {
    #[serde(flatten)]
    pub end: End,
    /// Seconds.
    pub stay: u32,
}
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct Trip {
    pub from: End,
    pub to: End,
    #[serde(default)]
    pub via: Vec<Via>,
    /// Each ride as `Ride` writes it, joined by spaces; "" on foot. None: a link of before December 2026 does not say which.
    pub rides: Option<String>,
    /// When to look from, in seconds since 1970. In the link only for a trip on foot.
    pub at: u32,
    #[serde(default)]
    pub arrive_by: bool,
}

const MOST_RIDES: usize = 15;
const MOST_VIAS: usize = 3;
/// The time is said in minutes, over and over after four years: it is the one nearest to now.
const MINUTES: u32 = 1 << 21;
/// The minutes from one departure to the next: seldom more than these.
const NEAR: u32 = 128;
const FAR: u32 = 3 * 1440;
const STAY: u32 = 721;
/// The first number: so many rides less one, from the stop of the first to the stop of the last, and nothing else to say. This: what is said besides follows.
const MORE: u32 = 6;
/// (the upper half is free, for what a later link may say)
const HEAD: u32 = 512;
/// So long before the first departure the search begins: at its stop, and where one walks there.
const BEFORE_S: u32 = 60;
const WALK_S: u32 = 15 * 60;

// The numbers of Swiss stations as they are given, without the gaps between them. Then what is none of them.
const LOW: u32 = 100_000;
const HIGH: u32 = 1_100_000;
const BLOCKS: u32 = 4;
const BLOCK: u32 = 10_000;
const UIC: u32 = LOW + BLOCKS * BLOCK;
const OTHER: u32 = UIC + 1;
const POINT: u32 = UIC + 2;
const PLACES: u32 = UIC + 3;
const SLOID: &str = "st:Parentch:1:sloid:";
const PARENT: &str = "st:Parent";
const UICS: u32 = 10_000_000;
const LONGEST_ID: u32 = 64;

/// The area with stops and ways, to about a metre and a half.
const LAT: (f64, u32) = (40.0, 12);
const LON: (f64, u32) = (0.0, 20);
const PER_DEGREE: u32 = 40_000;

fn number(digits: &str) -> Option<u32> {
    digits.parse().ok().filter(|n: &u32| n.to_string() == digits)
}
fn write_station(id: &str, out: &mut Fields) -> Option<()> {
    let sloid = id.strip_prefix(SLOID).and_then(number).and_then(|n| {
        let (block, rest) = (n.checked_sub(HIGH).map(|n| n / LOW), n % LOW);
        match block {
            Some(b) => (b < BLOCKS && rest < BLOCK).then_some(LOW + b * BLOCK + rest),
            None => (0 < n && n < LOW).then_some(n),
        }
    });
    if let Some(code) = sloid {
        out.put(code, PLACES);
    } else if let Some(n) = id.strip_prefix(PARENT).and_then(number).filter(|&n| n < UICS) {
        out.put(UIC, PLACES);
        out.put(n, UICS);
    } else {
        let rest = id.strip_prefix("st:")?;
        if rest.is_empty() || rest.len() >= LONGEST_ID as usize || rest.contains(['|', ' ']) {
            return None;
        }
        out.put(OTHER, PLACES);
        out.put(rest.len() as u32, LONGEST_ID);
        rest.bytes().for_each(|b| out.put(b.into(), 256));
    }
    Some(())
}
fn station_of(code: u32, from: &mut Digits) -> Option<String> {
    Some(match code {
        n if n < LOW => format!("{SLOID}{n}"),
        n if n < UIC => format!("{SLOID}{}", HIGH + (n - LOW) / BLOCK * LOW + (n - LOW) % BLOCK),
        UIC => format!("{PARENT}{}", from.take(UICS)),
        OTHER => {
            let id = (0..from.take(LONGEST_ID)).map(|_| from.take(256) as u8).collect();
            format!("st:{}", String::from_utf8(id).ok()?)
        }
        _ => return None,
    })
}
fn read_station(from: &mut Digits) -> Option<String> {
    let code = from.take(PLACES);
    station_of(code, from)
}
fn write_end(end: &End, out: &mut Fields) -> Option<()> {
    if let Some(id) = end.id.as_deref().filter(|id| id.starts_with("st:")) {
        return write_station(id, out);
    }
    let step = |v: Option<f64>, (from, wide): (f64, u32)| {
        let n = ((v? - from) * f64::from(PER_DEGREE)).round();
        (0.0..=f64::from(wide * PER_DEGREE)).contains(&n).then_some(n as u32)
    };
    let (lat, lon) = (step(end.lat, LAT)?, step(end.lon, LON)?);
    out.put(POINT, PLACES);
    out.put(lat, LAT.1 * PER_DEGREE + 1);
    out.put(lon, LON.1 * PER_DEGREE + 1);
    Some(())
}
fn read_end(from: &mut Digits) -> Option<End> {
    let code = from.take(PLACES);
    if code != POINT {
        return Some(End { id: Some(station_of(code, from)?), ..End::default() });
    }
    let mut degrees = |(first, wide): (f64, u32)| {
        let v = first + f64::from(from.take(wide * PER_DEGREE + 1)) / f64::from(PER_DEGREE);
        Some((v * 1e6).round() / 1e6)
    };
    Some(End { lat: degrees(LAT), lon: degrees(LON), ..End::default() })
}

/// The part after the preview host, or just a fragment on the website for a walk between pins.
/// Only station IDs may reach the preview server. With points, preview the public rides and
/// keep the complete short key in the fragment, which browsers omit from HTTP requests.
pub fn send(trip: &Trip) -> Option<String> {
    let key = write(trip)?;
    let station = |e: &End| e.id.as_deref().is_some_and(|id| id.starts_with("st:"));
    if station(&trip.from) && station(&trip.to) && trip.via.iter().all(|v| station(&v.end)) {
        return Some(format!("/j/{key}"));
    }
    let rides = Ride::read(trip.rides.as_deref()?)?;
    let (Some(first), Some(last)) = (rides.first(), rides.last()) else {
        return Some(format!("#{key}"));
    };
    let public = Trip {
        from: End { id: Some(first.from.clone()), ..End::default() },
        to: End { id: Some(last.to.clone()), ..End::default() },
        via: vec![],
        ..trip.clone()
    };
    Some(format!("/j/{}#{key}", write(&public)?))
}

/// The trip as the end of a link, after the "#": letters and digits alone, which no messenger cuts off or takes for something else. None: it cannot be said.
pub fn write(trip: &Trip) -> Option<String> {
    let rides = Ride::read(trip.rides.as_deref()?)?;
    if rides.len() > MOST_RIDES || trip.via.len() > MOST_VIAS {
        return None;
    }
    let from_stop = rides.first().is_some_and(|r| trip.from.id.as_ref() == Some(&r.from));
    let to_stop = rides.last().is_some_and(|r| trip.to.id.as_ref() == Some(&r.to));
    let (n, mut out) = (rides.len() as u32, Fields::default());
    if from_stop && to_stop && trip.via.is_empty() && n <= MORE {
        out.put(n - 1, MORE + 1);
    } else {
        out.put(MORE, MORE + 1);
        out.put(n * 16 + u32::from(from_stop) * 8 + u32::from(to_stop) * 4 + trip.via.len() as u32, HEAD);
        if !from_stop {
            write_end(&trip.from, &mut out)?;
        }
        if !to_stop {
            write_end(&trip.to, &mut out)?;
        }
        for v in &trip.via {
            write_end(&v.end, &mut out)?;
            out.put(Some(v.stay.saturating_add(30) / 60).filter(|&m| m < STAY)?, STAY);
        }
    }
    out.put(rides.first().map_or(trip.at, |r| r.dep) / 60 % MINUTES, MINUTES);
    let mut before: Option<&Ride> = None;
    for r in &rides {
        if r.from == r.to {
            return None; // (nobody rides so: most links that are not whole say it)
        }
        if let Some(b) = before {
            let wait = (r.dep / 60).checked_sub(b.dep / 60).filter(|&w| w < FAR)?;
            out.put(wait.min(NEAR), NEAR + 1);
            if wait >= NEAR {
                out.put(wait, FAR);
            }
            out.put(u32::from(b.to != r.from), 2);
        }
        if before.is_none_or(|b| b.to != r.from) {
            write_station(&r.from, &mut out)?;
        }
        write_station(&r.to, &mut out)?;
        out.put(r.check()?, rides::CHECKS);
        before = Some(r);
    }
    Some(out.text())
}

/// What a link says, "#" and all before it left out. `now`: in seconds since 1970. None: it is none, or not whole any more.
pub fn read(link: &str, now: u32) -> Option<Trip> {
    if link.starts_with("j1.") {
        return Some(snapshot::open(link)?.trip);
    }
    if let Some(old) = link.strip_prefix("r=") {
        return old::read(old);
    }
    let trip = read_new(&mut Digits::of(link)?, now)?;
    // (only what an app would write. One that has lost a letter may still say a trip: of stations that mostly do not exist)
    (write(&trip)? == link).then_some(trip)
}
fn read_new(from: &mut Digits, now: u32) -> Option<Trip> {
    let (mut n, mut start, mut goal, mut via) = (from.take(MORE + 1) + 1, None, None, Vec::new());
    if n > MORE {
        let head = from.take(HEAD);
        n = head / 16;
        if n as usize > MOST_RIDES {
            return None;
        }
        if head & 8 == 0 {
            start = Some(read_end(from)?);
        }
        if head & 4 == 0 {
            goal = Some(read_end(from)?);
        }
        for _ in 0..head % 4 {
            via.push(Via { end: read_end(from)?, stay: from.take(STAY) * 60 });
        }
    }
    let first = nearest(from.take(MINUTES), now / 60)?;
    let mut rides: Vec<Ride> = Vec::new();
    for _ in 0..n {
        let (mut dep, mut board) = (first * 60, None);
        if let Some(b) = rides.last() {
            let wait = Some(from.take(NEAR + 1)).filter(|&w| w < NEAR).unwrap_or_else(|| from.take(FAR));
            dep = b.dep.checked_add(wait * 60)?;
            board = (from.take(2) == 0).then(|| b.to.clone());
        }
        let board = match board {
            Some(same) => same,
            None => read_station(from)?,
        };
        let to = read_station(from)?;
        rides.push(Ride { from: board, dep, to, line: rides::checked(from.take(rides::CHECKS)) });
    }
    let stop = |id: &String| End { id: Some(id.clone()), ..End::default() };
    let before = match (rides.is_empty(), &start) {
        (true, _) => 0,
        (_, Some(_)) => WALK_S + BEFORE_S,
        _ => BEFORE_S,
    };
    Some(Trip {
        from: start.or_else(|| rides.first().map(|r| stop(&r.from)))?,
        to: goal.or_else(|| rides.last().map(|r| stop(&r.to)))?,
        via,
        rides: Some(Ride::write(&rides)),
        at: (first * 60).checked_sub(before)?,
        arrive_by: false,
    })
}
/// The minute nearest to `now` that is `said`, where the count begins anew after `MINUTES`.
fn nearest(said: u32, now: u32) -> Option<u32> {
    let least = i64::from(now) - i64::from(MINUTES / 2);
    let t = least + (i64::from(said) - least).rem_euclid(i64::from(MINUTES));
    u32::try_from(t).ok().filter(|t| t.checked_mul(60).is_some())
}

#[cfg(test)]
mod tests;
