//! A scheduled itinerary that can be read without a timetable. The middle of the token is also a
//! normal share link. It already carries the stops, vias, stays and departure minutes.
use super::{digits::*, read, write, Ride, Trip, MINUTES};
use serde::{Deserialize, Serialize};
use std::sync::LazyLock;

const LIMIT: usize = 1800;
const DAY: u32 = 86400;
const MAX_WALKS: usize = 24;
const TEXT: u32 = 256;
const PREFIXES: [&str; 7] = ["", "IC", "IR", "RE", "S", "R", "EC"];

#[derive(Debug, Serialize, Deserialize, PartialEq)]
pub struct Schedule {
    pub from: String,
    pub to: String,
    pub via: Vec<String>,
    pub rides: Vec<Service>,
    pub walks: Vec<Walk>,
    pub dep: u32,
    pub arr: u32,
}

#[derive(Debug, Serialize, Deserialize, PartialEq)]
pub struct Service {
    pub from: Stop,
    pub to: Stop,
    pub dep: u32,
    pub arr: u32,
    pub line: String,
    pub towards: String,
    pub stay: bool,
}

#[derive(Debug, Serialize, Deserialize, PartialEq)]
pub struct Stop {
    pub name: String,
    pub platform: String,
    /// Platform position, in hundred-thousandths of a degree.
    pub pos: Option<[i32; 2]>,
}

#[derive(Debug, Serialize, Deserialize, PartialEq)]
pub struct Walk {
    /// The number of rides before this walk.
    pub after: usize,
    pub seconds: u32,
    pub metres: u32,
}

#[derive(Debug, Serialize)]
pub struct Snapshot {
    pub trip: Trip,
    pub schedule: Schedule,
}

// Frozen, sorted by name. Unknown names are always carried in full. The centre is only a
// prediction for the coordinates, never a substitute for the actual platform.
type Station = (&'static str, [i32; 2]);
static STATIONS: LazyLock<Vec<Station>> = LazyLock::new(|| {
    include_str!("stations-v1.tsv")
        .lines()
        .map(|row| {
            let mut fields = row.split('\t');
            (fields.next().unwrap(), std::array::from_fn(|_| fields.next().unwrap().parse().unwrap()))
        })
        .collect()
});
fn station(name: &str) -> Option<usize> {
    STATIONS.binary_search_by_key(&name, |s| s.0).ok()
}

#[derive(Default)]
struct Words(Vec<String>);

impl Words {
    // A reference to earlier text, a common station or a literal. Empty platform labels are frequent.
    fn put(&mut self, out: &mut Fields, word: &str) -> Option<()> {
        if word.len() >= TEXT as usize || word.chars().any(char::is_control) {
            return None;
        }
        if word.is_empty() {
            out.put(0, 4);
        } else if let Some(i) = self.0.iter().position(|w| w == word) {
            out.put(1, 4);
            out.put(i as u32, self.0.len() as u32);
        } else {
            if let Some(i) = station(word) {
                out.put(2, 4);
                out.put(i as u32, STATIONS.len() as u32);
            } else {
                out.put(3, 4);
                out.put(word.len().min(15) as u32, 16);
                if word.len() >= 15 {
                    out.put(word.len() as u32, TEXT);
                }
                for b in word.bytes() {
                    out.put(u32::from(b), 256);
                }
            }
            self.0.push(word.into());
        }
        Some(())
    }

    fn take(&mut self, src: &mut Digits) -> Option<String> {
        let word = match src.take(4) {
            0 => return Some(String::new()),
            1 => return self.0.get(src.take(self.0.len().max(1) as u32) as usize).cloned(),
            2 => STATIONS[src.take(STATIONS.len() as u32) as usize].0.to_owned(),
            _ => {
                let n = match src.take(16) {
                    15 => src.take(TEXT),
                    n => n,
                };
                String::from_utf8((0..n).map(|_| src.take(256) as u8).collect()).ok()?
            }
        };
        self.0.push(word.clone());
        Some(word)
    }

    fn put_stop(&mut self, out: &mut Fields, stop: &Stop) -> Option<()> {
        if stop.name.trim().is_empty() {
            return None;
        }
        self.put(out, &stop.name)?;
        match super::number(&stop.platform) {
            Some(n) if n < 32 => out.put(n, 33),
            _ => {
                out.put(32, 33);
                self.put(out, &stop.platform)?;
            }
        }
        let Some([lat, lon]) = stop.pos else {
            out.put(0, 3);
            return Some(());
        };
        if lat.unsigned_abs() > 9_000_000 || lon.unsigned_abs() > 18_000_000 {
            return None;
        }
        if let Some([a, b]) = station(&stop.name).map(|i| STATIONS[i].1) {
            if (lat - a).abs() < 128 && (lon - b).abs() < 128 {
                out.put(1, 3);
                out.put((lat - a + 128) as u32, 256);
                out.put((lon - b + 128) as u32, 256);
                return Some(());
            }
        }
        out.put(2, 3);
        out.put((lat + 9_000_000) as u32, 18_000_001);
        out.put((lon + 18_000_000) as u32, 36_000_001);
        Some(())
    }

    fn take_stop(&mut self, src: &mut Digits) -> Option<Stop> {
        let name = self.take(src)?;
        let platform = match src.take(33) {
            32 => self.take(src)?,
            n => n.to_string(),
        };
        let pos = match src.take(3) {
            0 => None,
            1 => Some(STATIONS[station(&name)?].1.map(|v| v + src.take(256) as i32 - 128)),
            _ => Some([src.take(18_000_001) as i32 - 9_000_000, src.take(36_000_001) as i32 - 18_000_000]),
        };
        Some(Stop { name, platform, pos })
    }
}

// A short walk, including the time to board, is usually under 17 minutes.
fn walk_time(out: &mut Fields, s: u32) -> Option<()> {
    if s >= 3 * DAY {
        return None;
    }
    out.put(s.min(1023), 1024);
    if s >= 1023 {
        out.put(s, 3 * DAY)
    }
    Some(())
}
fn walk_seconds(src: &mut Digits) -> u32 {
    match src.take(1024) {
        1023 => src.take(3 * DAY),
        n => n,
    }
}

// Rides usually last whole minutes.
fn duration(out: &mut Fields, s: u32) -> Option<()> {
    if s >= 3 * DAY {
        return None;
    }
    if s.is_multiple_of(60) && s < 255 * 60 {
        out.put(s / 60, 256)
    } else {
        out.put(255, 256);
        out.put(s, 3 * DAY)
    }
    Some(())
}
fn seconds(src: &mut Digits) -> u32 {
    match src.take(256) {
        255 => src.take(3 * DAY),
        n => n * 60,
    }
}

// Detect a damaged or truncated message. This is a checksum, not authentication.
fn check(text: &str) -> u32 {
    let value = text.bytes().fold(0xffffu16, |mut crc, b| {
        crc ^= u16::from(b);
        for _ in 0..8 {
            crc = if crc & 1 == 0 { crc >> 1 } else { (crc >> 1) ^ 0x8408 };
        }
        crc
    });
    u32::from(!value)
}

pub fn pack(trip: &Trip, s: &Schedule) -> Option<String> {
    let key = write(trip)?;
    let rides = Ride::read(trip.rides.as_ref()?)?;
    if s.rides.len() != rides.len()
        || s.via.len() != trip.via.len()
        || s.walks.len() > MAX_WALKS
        || s.from.trim().is_empty()
        || s.to.trim().is_empty()
        || s.via.iter().any(|v| v.trim().is_empty())
        || s.dep > s.arr
        || s.arr - s.dep > 3 * DAY
        || (s.rides.is_empty() && s.walks.is_empty())
    {
        return None;
    }
    let first = rides.first().map_or(trip.at, |r| r.dep);
    let mut out = Fields::default();
    let mut words = Words::default();
    // The high part fixes the four-year window even when an old link is opened years later.
    out.put(first / 60 / MINUTES, 35);
    if rides.is_empty() {
        out.put(first % 60, 60)
    }
    for (service, r) in s.rides.iter().zip(&rides) {
        if service.dep != r.dep
            || service.dep < s.dep
            || service.arr > s.arr
            || service.line.trim().is_empty()
            || !super::same_line(&service.line, &r.line)
        {
            return None;
        }
        out.put(u32::from(service.dep % 60 != 0), 2);
        if service.dep % 60 != 0 {
            out.put(service.dep % 60, 60)
        }
        duration(&mut out, service.arr.checked_sub(service.dep)?)?;
        out.put(u32::from(service.stay), 2);
        words.put_stop(&mut out, &service.from)?;
        words.put_stop(&mut out, &service.to)?;
        let short = PREFIXES.iter().enumerate().find_map(|(i, prefix)| {
            let n = super::number(service.line.strip_prefix(prefix)?)?;
            (n < 100).then_some(i as u32 * 100 + n)
        });
        out.put(short.unwrap_or(700), 701);
        if short.is_none() {
            words.put(&mut out, &service.line)?
        }
        words.put(&mut out, &service.towards)?;
    }
    walk_time(&mut out, first.checked_sub(s.dep)?)?;
    walk_time(&mut out, s.arr.checked_sub(s.rides.last().map_or(first, |r| r.arr))?)?;
    words.put(&mut out, &s.from)?;
    words.put(&mut out, &s.to)?;
    for via in &s.via {
        words.put(&mut out, via)?
    }
    out.put(s.walks.len() as u32, MAX_WALKS as u32 + 1);
    for w in &s.walks {
        if w.after > rides.len() || w.metres >= 1 << 20 {
            return None;
        }
        out.put(w.after as u32, rides.len() as u32 + 1);
        walk_time(&mut out, w.seconds)?;
        out.put(w.metres.min(1023), 1024);
        if w.metres >= 1023 {
            out.put(w.metres, 1 << 20)
        }
    }
    if out.len() > LIMIT {
        return None;
    }
    out.put(1, 2);
    let body = format!("j1.{key}.{}", out.text());
    let mut checksum = Fields::default();
    checksum.put(check(&body) + 65536, 131072);
    let token = format!("{body}{}", checksum.text());
    (token.len() <= LIMIT).then_some(token)
}

pub fn open(token: &str) -> Option<Snapshot> {
    if token.len() > LIMIT || !token.is_ascii() {
        return None;
    }
    let (body, crc) = token.split_at_checked(token.len().checked_sub(3)?)?;
    let (key, data) = body.strip_prefix("j1.")?.split_once('.')?;
    if Digits::of(crc)?.take(131072) != check(body) + 65536 || !key.bytes().all(|b| b.is_ascii_alphanumeric()) {
        return None;
    }
    let mut src = Digits::of(data)?;
    let window = src.take(35);
    let now = (window * MINUTES + MINUTES / 2).saturating_mul(60);
    let mut trip = read(key, now)?;
    let mut names = Ride::read(trip.rides.as_ref()?)?;
    if names.is_empty() {
        trip.at = trip.at.checked_add(src.take(60))?;
    }
    let mut words = Words::default();
    let mut rides = Vec::new();
    for r in &mut names {
        let dep = r.dep.checked_add(if src.take(2) == 0 { 0 } else { src.take(60) })?;
        let arr = dep.checked_add(seconds(&mut src))?;
        let stay = src.take(2) == 1;
        let from = words.take_stop(&mut src)?;
        let to = words.take_stop(&mut src)?;
        let line = match src.take(701) {
            700 => words.take(&mut src)?,
            n => format!("{}{}", PREFIXES[(n / 100) as usize], n % 100),
        };
        let towards = words.take(&mut src)?;
        r.line = line.clone();
        r.dep = dep;
        rides.push(Service { from, to, dep, arr, line, towards, stay });
    }
    trip.rides = Some(Ride::write(&names));
    let first = rides.first().map_or(trip.at, |r| r.dep);
    let dep = first.checked_sub(walk_seconds(&mut src))?;
    let arr = rides.last().map_or(first, |r| r.arr).checked_add(walk_seconds(&mut src))?;
    let from = words.take(&mut src)?;
    let to = words.take(&mut src)?;
    let via = (0..trip.via.len()).map(|_| words.take(&mut src)).collect::<Option<_>>()?;
    let walks = (0..src.take(MAX_WALKS as u32 + 1))
        .map(|_| {
            let after = src.take(names.len() as u32 + 1) as usize;
            let seconds = walk_seconds(&mut src);
            let metres = match src.take(1024) {
                1023 => src.take(1 << 20),
                m => m,
            };
            Walk { after, seconds, metres }
        })
        .collect();
    let schedule = Schedule { from, to, via, rides, walks, dep, arr };
    (pack(&trip, &schedule)? == token).then_some(Snapshot { trip, schedule })
}
