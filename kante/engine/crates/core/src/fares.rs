//! Fares inside a tariff of zones (`region::ZoneTariff`, MVV's): the stops' zones from the network's file (the
//! `fares` step of the build makes `fares.bin`, [`FARES_SCHEMA`]), and the price of a journey from them and the
//! tariff's price lists. The server answers GetFare with it. How it is read: docs/regions.md, "Fares and passes".
//!
//! A ticket pays every ring from the innermost to the outermost one the journey's calls are in (a call: a stop the
//! vehicle calls at or passes, from boarding to getting off, on every ride), each once. A stop on a border is in two
//! rings and counts in whichever makes the ticket cheaper. The rings are counted (a double ring as two; one that
//! counts as two alone, so) and the price list of the day the journey starts gives the price of that many zones.
//! Where the tariff has a short trip and the journey is one, it costs the cheaper of the two.

use crate::region::{PriceList, ShortTrip, ZoneArea, ZoneTariff};
use crate::time::{self, Date};
use anyhow::{bail, Result};
use serde::{Deserialize, Serialize};
use std::path::Path;

pub const FARES_SCHEMA: &str = "fares-v1";

/// The stops' zones of every zone network of the regions built (`fares.bin`).
#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct Fares { pub networks: Vec<NetworkStops> }

/// A network's stops, by the key of their station in its registry.
#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct NetworkStops {
    /// `region::FareNetwork::id`: "mvv".
    pub network: String,
    /// What the file is, its date and the day it was taken (its `SOURCE`), for the credit.
    pub source: String,
    /// Sorted by `key`, each once.
    pub stops: Vec<ZoneStop>,
    /// The municipalities, by [`ZoneStop::place`].
    pub places: Vec<String>,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct ZoneStop {
    /// The station's key in its registry: a DHID of three fields, "de:09162:6".
    pub key: String,
    /// Its rings, as indexes into the tariff's `rings`: one, or two for a stop on a border ("M/1").
    pub rings: Vec<u8>,
    /// Its municipality, an index into [`NetworkStops::places`].
    pub place: u32,
}

impl Fares {
    pub fn network(&self, id: &str) -> Option<&NetworkStops> {
        self.networks.iter().find(|n| n.network == id)
    }
}

impl NetworkStops {
    pub fn stop(&self, key: &str) -> Option<&ZoneStop> {
        self.stops.binary_search_by(|s| s.key.as_str().cmp(key)).ok().map(|i| &self.stops[i])
    }
}

/// Reads a network's stops from its folder (`region::Source` of format "mvv-zones": `*.csv` of MVV's columns
/// `Globale ID`, `Tarifzone TSR` and `Gemeindegebiet`, `;`-separated, and `SOURCE`). Rows without a key, or with a
/// zone the tariff has no ring for, are left out and named in `skipped`; a key on two rows has both rows' rings.
pub fn read_zones(dir: &Path, format: &str, network: &str, tariff: &ZoneTariff) -> Result<(NetworkStops, Vec<String>)> {
    if format != "mvv-zones" { bail!("{network}: no reader for fare zones of format {format:?}"); }
    let mut files: Vec<_> = std::fs::read_dir(dir)?
        .filter_map(|e| e.ok().map(|e| e.path()))
        .filter(|p| p.extension().is_some_and(|x| x == "csv"))
        .collect();
    files.sort();
    let [file] = files.as_slice() else { bail!("{}: one CSV file expected, {} found", dir.display(), files.len()); };
    let source = std::fs::read_to_string(dir.join("SOURCE")).map(|t| t.trim().to_string()).unwrap_or_default();
    let (mut out, mut skipped) = (NetworkStops { network: network.into(), source, ..Default::default() }, Vec::new());
    let rows = crate::holidays::read_table(file)?;
    if rows.first().is_some_and(|r| !["Globale ID", "Tarifzone TSR", "Gemeindegebiet"].iter().all(|c| r.iter().any(|(k, _)| k == c))) {
        bail!("{}: not the columns of MVV's zones (Globale ID, Tarifzone TSR, Gemeindegebiet)", file.display());
    }
    let mut stops: Vec<ZoneStop> = Vec::with_capacity(rows.len());
    for (i, row) in rows.iter().enumerate() {
        let f = |name: &str| crate::holidays::field(row, name);
        let (key, zone, place) = (f("Globale ID"), f("Tarifzone TSR"), f("Gemeindegebiet"));
        let rings: Option<Vec<u8>> = zone.split('/').map(|z| tariff.rings.iter().position(|r| *r == z.trim()).map(|i| i as u8)).collect();
        match rings {
            Some(rings) if !key.is_empty() && !rings.is_empty() && rings.len() <= 2 => {
                let place = out.places.iter().position(|p| p == place).unwrap_or_else(|| { out.places.push(place.into()); out.places.len() - 1 }) as u32;
                stops.push(ZoneStop { key: key.into(), rings, place });
            }
            _ => skipped.push(format!("{}: row {}: key {key:?}, zone {zone:?}", file.display(), i + 2)),
        }
    }
    stops.sort_by(|a, b| a.key.cmp(&b.key));
    for s in stops {
        match out.stops.last_mut() {
            Some(last) if last.key == s.key => {
                for r in s.rings { if !last.rings.contains(&r) { last.rings.push(r); } }
                last.rings.sort_unstable();
            }
            _ => out.stops.push(s),
        }
    }
    Ok((out, skipped))
}

/// What a journey pays: the rings from `inner` to `outer` (indexes into the tariff's `rings`), counted as `zones`.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Paid { pub inner: u8, pub outer: u8, pub zones: u32 }

/// The rings a journey pays and how many zones they count, from its calls' rings (each one ring, or two on a
/// border): of every choice of ring at the border stops, the one that counts least. None without a call.
pub fn paid(tariff: &ZoneTariff, calls: &[&[u8]]) -> Option<Paid> {
    let weight = |r: u8| if tariff.double.contains(&tariff.rings[r as usize]) { 2 } else { 1 };
    let count = |inner: u8, outer: u8| -> u32 {
        let all: u32 = (inner..=outer).map(weight).sum();
        if inner == outer && tariff.double_alone.contains(&tariff.rings[inner as usize]) { all.max(2) } else { all }
    };
    // the rings that must be paid (stops in one ring), and the different choices left (border stops outside them)
    let fixed: Vec<u8> = calls.iter().filter(|c| c.len() == 1).map(|c| c[0]).collect();
    let span = |it: &mut dyn Iterator<Item = u8>| it.fold(None, |acc: Option<(u8, u8)>, r| Some(acc.map_or((r, r), |(a, b)| (a.min(r), b.max(r)))));
    let fixed_span = span(&mut fixed.iter().copied());
    let mut open: Vec<&[u8]> = Vec::new();
    for c in calls.iter().filter(|c| c.len() > 1) {
        if !fixed_span.is_some_and(|(a, b)| c.iter().any(|r| (a..=b).contains(r))) && !open.contains(c) {
            open.push(c);
        }
    }
    if open.len() > 16 { return None; } // (rings of one network: never)
    let mut best: Option<Paid> = None;
    for choice in 0u32..1 << open.len() {
        let picked = open.iter().enumerate().map(|(i, c)| c[(choice >> i & 1) as usize % c.len()]);
        if let Some((inner, outer)) = span(&mut fixed.iter().copied().chain(picked)) {
            let zones = count(inner, outer);
            if best.is_none_or(|b| zones < b.zones) { best = Some(Paid { inner, outer, zones }); }
        }
    }
    best
}

/// The price list of a day: the last one from that day or before. None before the first.
pub fn price_list(tariff: &ZoneTariff, day: Date) -> Option<&'static PriceList> {
    tariff.prices.iter().rev().find(|p| time::parse_date(p.from).is_some_and(|from| from <= day))
}

/// The price of `zones` zones in cents by a list, for a journey of `seconds` from its first departure to its last
/// arrival; None when the ticket would not hold that long.
pub fn price(list: &PriceList, zones: u32, seconds: i64) -> Option<u32> {
    let hours = list.hours.iter().rev().find(|(from, _)| *from <= zones).map(|&(_, h)| h)?;
    (seconds <= hours as i64 * 3600).then(|| list.cents[(zones.max(1) as usize).min(list.cents.len()) - 1])
}

/// A ride as a tariff prices it: what it is on, and the stations it calls at or passes from boarding to getting off
/// (each its key in its registry and its name).
pub struct Ride<'a> {
    pub mode: crate::Mode,
    pub route_type: u16,
    pub category: &'a str,
    pub line: &'a str,
    pub stations: Vec<(&'a str, &'a str)>,
}

/// A journey's price in a tariff.
#[derive(Debug)]
pub struct Quote {
    /// In cents.
    pub cents: u32,
    /// What it is a price of: the tariff's `product`, or its short trip's.
    pub product: &'static str,
    /// The rings paid as people say them ("M–2") and how many zones they count; "" and 0 for a short trip, which
    /// is not priced by zones.
    pub zones: String,
    pub zone_count: u32,
    pub list: &'static PriceList,
}

/// The price of a journey of `rides` in network `name`'s tariff, from its first departure `start` to its last arrival
/// `end` (seconds from 1970-01-01 in the timetable's days: day × 86,400 + the seconds of the day). Err says why it has
/// none: a ride on a trip the tickets do not hold on, a station the network has no zone for, a day before its first
/// price list, a journey longer than its ticket holds. A journey that is a short trip costs the cheaper of the two.
///
/// A station the stops' file lacks takes its zone from the tariff's area it is in ([`ZoneArea`]): its ring, or that
/// ring's border; the journey is priced when every reading gives the same ticket, and has none otherwise.
pub fn quote(name: &str, tariff: &ZoneTariff, stops: &NetworkStops, rides: &[Ride], start: i64, end: i64) -> Result<Quote, String> {
    // each call's readings: its stop of the file, or those of its area
    let (mut readings, mut unsure): (Vec<Vec<ZoneStop>>, Vec<(String, &ZoneArea)>) = (Vec::new(), Vec::new());
    for r in rides {
        if !tariff.trips.takes(r.mode, r.route_type, r.category) {
            return Err(format!("{name}: its tickets do not hold on {} {}", r.category, r.line));
        }
        for (key, station) in &r.stations {
            if let Some(s) = stops.stop(key) {
                readings.push(vec![s.clone()]);
                continue;
            }
            let area = tariff.areas.iter().find(|a| key.starts_with(a.stations)).ok_or_else(|| format!("{name}: no zone for {station} ({key})"))?;
            let ring = |z: &str| tariff.rings.iter().position(|r| *r == z).map(|i| i as u8);
            let (Some(at), place) = (ring(area.ring), stops.places.iter().position(|p| p == area.place).map_or(u32::MAX, |p| p as u32)) else {
                return Err(format!("{name}: no ring {} for {station} ({key})", area.ring));
            };
            let mut these = vec![ZoneStop { key: (*key).into(), rings: vec![at], place }];
            for other in area.or_border.iter().filter_map(|z| ring(z)) {
                let mut rings = vec![at, other];
                rings.sort_unstable();
                these.push(ZoneStop { key: (*key).into(), rings, place });
            }
            if these.len() > 1 && !unsure.iter().any(|(s, _)| s.ends_with(&format!("({key})"))) {
                unsure.push((format!("{station} ({key})"), area));
            }
            readings.push(these);
        }
    }
    let n: usize = readings.iter().map(Vec::len).product();
    if n > 64 { return Err(format!("{name}: {} stations not in its zone file", unsure.len())); }
    let mut first: Option<Quote> = None;
    for mut k in 0..n {
        let calls: Vec<&ZoneStop> = readings.iter().map(|r| { let s = &r[k % r.len()]; k /= r.len(); s }).collect();
        let q = quote_calls(name, tariff, stops, rides, &calls, start, end)?;
        match &first {
            None => first = Some(q),
            Some(f) if (f.cents, f.product, &f.zones) == (q.cents, q.product, &q.zones) => {}
            Some(_) => {
                let (stations, area) = (unsure.iter().map(|(s, _)| s.as_str()).collect::<Vec<_>>().join(", "), unsure[0].1);
                return Err(format!("{name}: {stations} not in its zone file; in {} it is in zone {}, perhaps on its border with {}, and the price is not the same in both", area.place, area.ring, area.or_border.join(", ")));
            }
        }
    }
    first.ok_or_else(|| format!("{name}: no call"))
}

/// The price of a journey whose calls are in these stops (in order).
fn quote_calls(name: &str, tariff: &ZoneTariff, stops: &NetworkStops, rides: &[Ride], calls: &[&ZoneStop], start: i64, end: i64) -> Result<Quote, String> {
    let rings: Vec<&[u8]> = calls.iter().map(|s| s.rings.as_slice()).collect();
    let paid = paid(tariff, &rings).ok_or_else(|| format!("{name}: no call"))?;
    let day = start.div_euclid(86_400) as Date;
    let list = price_list(tariff, day).ok_or_else(|| format!("{name}: no price list on {}", time::fmt_date(day)))?;
    let short = tariff.short_trip.as_ref().zip(list.short)
        .filter(|(s, _)| short_trip(s, stops, rides, calls, end - start))
        .map(|(s, cents)| Quote { cents, product: s.product, zones: String::new(), zone_count: 0, list });
    let zoned = price(list, paid.zones, end - start)
        .map(|cents| Quote { cents, product: tariff.product, zones: zones_label(tariff, paid), zone_count: paid.zones, list })
        .ok_or_else(|| format!("{name}: {} min is longer than a ticket of {} zones holds", (end - start) / 60, paid.zones));
    match (short, zoned) {
        (Some(s), Ok(z)) => Ok(if s.cents < z.cents { s } else { z }),
        (Some(s), Err(_)) => Ok(s),
        (None, z) => z,
    }
}

/// Whether a journey of `rides` (their stations' stops `calls`, in order) taking `seconds` is a short trip.
fn short_trip(rule: &ShortTrip, stops: &NetworkStops, rides: &[Ride], calls: &[&ZoneStop], seconds: i64) -> bool {
    if seconds > rule.minutes as i64 * 60 { return false; }
    let fast = |r: &Ride| rule.fast_modes.contains(&r.mode) || (r.mode == crate::Mode::Bus && rule.fast_lines.iter().any(|p| r.line.starts_with(p)));
    // one bus ride in one municipality, where the tariff has that rule
    if let (Some(except), [ride]) = (rule.town_bus_except, rides) {
        let place = calls.first().map(|s| s.place);
        if ride.mode == crate::Mode::Bus && !fast(ride) && calls.iter().all(|s| Some(s.place) == place)
            && place.and_then(|p| stops.places.get(p as usize)).is_some_and(|p| !except.contains(&p.as_str()))
        {
            return true;
        }
    }
    let after = |r: &Ride| r.stations.len().saturating_sub(1) as u32;
    rides.iter().map(after).sum::<u32>() <= rule.stops && rides.iter().filter(|r| fast(r)).map(after).sum::<u32>() <= rule.fast_stops
}

/// The rings paid as people say them: "M–2", "3–4", "M".
pub fn zones_label(tariff: &ZoneTariff, paid: Paid) -> String {
    let (a, b) = (tariff.rings[paid.inner as usize], tariff.rings[paid.outer as usize]);
    if a == b { a.into() } else { format!("{a}–{b}") }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::region::{FareNetwork, Pricing, DE};
    use crate::Mode::{Bus, Metro, Rail, Tram};

    fn mvv() -> &'static ZoneTariff { DE.zone_tariffs().find(|(n, _)| n.id == "mvv").map(|(_, t)| t).unwrap() }
    fn ring(z: &str) -> u8 { mvv().rings.iter().position(|r| *r == z).unwrap() as u8 }
    fn mk_stops(places: &[&str], rows: &[(&str, &str, u32)]) -> NetworkStops {
        let mut stops: Vec<_> = rows.iter().map(|&(k, z, place)| ZoneStop { key: k.into(), rings: z.split('/').map(ring).collect(), place }).collect();
        stops.sort_by(|a, b| a.key.cmp(&b.key));
        NetworkStops { network: "mvv".into(), source: String::new(), stops, places: places.iter().map(|&s| s.into()).collect() }
    }
    fn ride(mode: crate::Mode, route_type: u16, category: &'static str, line: &'static str, at: &[&'static str]) -> Ride<'static> {
        Ride { mode, route_type, category, line, stations: at.iter().map(|&k| (k, k)).collect() }
    }
    fn pr(s: &NetworkStops, rs: &[Ride], start: i64, min: i64) -> Result<(u32, &'static str, String), String> {
        quote("MVV", mvv(), s, rs, start, start + min * 60).map(|q| (q.cents, q.product, q.zones))
    }

    #[test]
    fn rings_and_price_lists() {
        // M twice, every ring between innermost and outermost, border in cheaper ring, zone 1 alone as M.
        let cases: &[(&[&str], &str, u32)] = &[
            (&["M", "M"], "M", 2), (&["5", "5", "5"], "5", 1), (&["1", "1"], "1", 2), (&["M", "1", "2"], "M–2", 4),
            (&["3", "4"], "3–4", 2), (&["3", "2", "1", "M", "1", "2", "3"], "M–3", 5), (&["M", "M/1"], "M", 2),
            (&["M/1", "1", "1/2"], "1", 2), (&["M/1", "1/2", "2"], "1–2", 2), (&["4/5", "5/6"], "5", 1),
            (&["1/2", "3", "3/4"], "2–3", 2), (&["1/2", "3/4"], "2–3", 2), (&["1/2", "3"], "2–3", 2),
        ];
        for &(zs, lbl, want) in cases {
            let c: Vec<Vec<u8>> = zs.iter().map(|z| z.split('/').map(ring).collect()).collect();
            let refs: Vec<&[u8]> = c.iter().map(Vec::as_slice).collect();
            let p = paid(mvv(), &refs).unwrap();
            assert_eq!((zones_label(mvv(), p).as_str(), p.zones), (lbl, want));
        }
        assert_eq!(paid(mvv(), &[]), None);

        let d = |s: &str| time::parse_date(s).unwrap();
        assert!(price_list(mvv(), d("2025-12-31")).is_none());
        let (y26, y27) = (price_list(mvv(), d("2026-12-31")).unwrap(), price_list(mvv(), d("2027-01-01")).unwrap());
        assert_eq!((y26.from, y27.from), ("2026-01-01", "2027-01-01"));
        assert_eq!((price(y26, 1, 600), price(y26, 2, 3600), price(y27, 9, 3600), price(y27, 16, 3600)), (Some(270), Some(420), Some(1890), Some(2940)));
        assert_eq!((price(y27, 2, 2 * 3600 + 1), price(y27, 3, 2 * 3600 + 1), price(y27, 7, 5 * 3600)), (None, Some(640), Some(1510)));
    }

    #[test]
    fn quote_short_trips_and_area_fallbacks() {
        let day = time::parse_date("2027-03-01").unwrap() as i64 * 86_400 + 8 * 3600;
        let short = Ok((210, "short trip", String::new()));

        // Whole journey pricing, year selection, and rejection reasons.
        let s0 = mk_stops(&["München"], &[("de:1:a", "M", 0), ("de:1:b", "M/1", 0), ("de:1:c", "1", 0), ("de:1:d", "2", 0)]);
        let q = quote("MVV", mvv(), &s0, &[ride(Metro, 3, "U", "1", &["de:1:a", "de:1:b"]), ride(Bus, 3, "B", "1", &["de:1:c", "de:1:d"])], day, day + 3660).unwrap();
        assert_eq!((q.cents, q.zones.as_str(), q.zone_count, q.list.from, q.product), (860, "M–2", 4, "2027-01-01", "single ticket"));
        let q26 = quote("MVV", mvv(), &s0, &[ride(Tram, 3, "T", "1", &["de:1:a", "de:1:b", "de:1:c", "de:1:d", "de:1:b"])], day - 400 * 86_400, day + 3660 - 400 * 86_400).unwrap();
        assert_eq!((q26.cents, q26.zones.as_str(), q26.list.from), (860, "M–2", "2026-01-01"));
        assert!(pr(&s0, &[ride(Rail, 2, "ICE", "1", &["de:1:a", "de:1:c"])], day, 60).unwrap_err().contains("ICE"));
        assert!(pr(&s0, &[ride(Bus, 3, "B", "1", &["de:1:a", "de:1:zz"])], day, 60).unwrap_err().contains("de:1:zz"));
        assert!(pr(&s0, &[ride(Bus, 3, "B", "1", &["de:1:a", "de:1:b", "de:1:c", "de:1:d", "de:1:c"])], day, 240).is_err());
        assert!(pr(&s0, &[ride(Bus, 3, "B", "1", &["de:1:a"])], day - 800 * 86_400, 60).unwrap_err().contains("no price list"));
        assert!(pr(&s0, &[ride(Bus, 201, "B", "1", &["de:1:a", "de:1:b"])], day, 60).is_err());

        // Short trip rules (4 stops / 2 fast / 60 min / town bus outside Munich).
        let s1 = mk_stops(&["München", "Dachau", "Karlsfeld"], &[
            ("m1", "M", 0), ("m2", "M", 0), ("m3", "M", 0), ("m4", "M", 0), ("m5", "M", 0), ("m6", "M", 0),
            ("d1", "1", 1), ("d2", "1", 1), ("d3", "1", 1), ("d4", "1", 1), ("d5", "1", 1), ("d6", "1/2", 1), ("k1", "2", 2),
        ]);
        let r = |m, l: &'static str, at: &[&'static str]| ride(m, 3, "", l, at);
        assert_eq!(pr(&s1, &[r(Tram, "19", &["m1", "m2", "m3", "m4", "m5"])], day, 12), short);
        assert_eq!(pr(&s1, &[r(Tram, "19", &["m1", "m2", "m3", "m4", "m5", "m6"])], day, 12), Ok((420, "single ticket", "M".into())));
        assert_eq!(pr(&s1, &[r(Metro, "U3", &["m1", "m2", "m3"]), r(Bus, "58", &["m3", "m4", "m5"])], day, 20), short);
        assert_eq!(pr(&s1, &[r(Bus, "722", &["d1", "d2", "d3", "d4", "d5", "d6"])], day, 25), short);
        assert_eq!(pr(&s1, &[r(Bus, "722", &["d6", "k1"])], day, 5), short);
        for (rd, min) in [
            (r(Metro, "U3", &["m1", "m2", "m3", "m4"]), 8), (r(Bus, "X30", &["m1", "m2", "m3", "m4"]), 8),
            (r(Tram, "19", &["m1", "m2"]), 61), (r(Bus, "722", &["d1", "d2", "d3", "d4", "d5", "k1"]), 25),
            (r(Bus, "58", &["m1", "m2", "m3", "m4", "m5", "m6"]), 25), (r(Rail, "S2", &["d1", "d2", "d3", "d4", "d5"]), 25),
            (r(Bus, "X80", &["d1", "d2", "d3", "d4", "d5"]), 25),
        ] {
            assert_eq!(pr(&s1, &[rd], day, min).unwrap().1, "single ticket");
        }

        // Missing station in München (Carl-Wery-Straße) read by its ZoneArea (M or M/1).
        let s2 = mk_stops(&["München", "Ottobrunn"], &[("de:09162:1", "M", 0), ("de:09162:5", "M/1", 0), ("de:09184:2235", "M/1", 1), ("de:09184:3000", "1", 1), ("de:09184:4000", "2", 1)]);
        let cw = "de:09162:1063";
        let journey = [r(Rail, "S3", &["de:09162:1", "de:09162:5"]), r(Metro, "U5", &["de:09162:5", cw]), r(Bus, "210", &[cw, "de:09184:2235", "de:09184:2235", "de:09184:2235"])];
        assert_eq!(pr(&s2, &journey, day, 40), Ok((420, "single ticket", "M".into())));
        assert_eq!(pr(&s2, &[r(Bus, "55", &[cw, "de:09162:1"])], day, 10), short);
        let e = pr(&s2, &[r(Bus, "210", &[cw, "de:09184:3000"])], day, 70).unwrap_err();
        assert!(e.contains("de:09162:1063") && e.contains("München") && e.contains("not the same"), "{e}");
        assert!(pr(&s2, &[r(Bus, "210", &[cw, "de:09184:4000"])], day, 70).is_err());
        let e = pr(&s2, &[r(Bus, "210", &["de:09184:2235", "de:09184:9999"])], day, 70).unwrap_err();
        assert!(e.contains("no zone for") && e.contains("de:09184:9999"), "{e}");
    }

    #[test]
    fn the_zones_file_is_read_by_its_columns() {
        let dir = std::env::temp_dir().join(format!("kante-fares-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        std::fs::write(dir.join("zones.csv"), "Gemeindegebiet;Tarifzone TSR;Globale ID\nMünchen;M;de:09162:1\nMünchen;M/1;de:09162:5\nX;99;de:09999:9\nX;3;\nDachau;2;de:09174:11\nDachau;1/2;de:09174:11\n").unwrap();
        std::fs::write(dir.join("SOURCE"), "MVV, Haltestellen_Tarifzonen_s26.csv, Stand 2026-04-28, retrieved 2026-12-15\n").unwrap();
        let (n, skipped) = read_zones(&dir, "mvv-zones", "mvv", mvv()).unwrap();
        std::fs::remove_dir_all(&dir).ok();
        assert_eq!((skipped.len(), n.source.as_str()), (2, "MVV, Haltestellen_Tarifzonen_s26.csv, Stand 2026-04-28, retrieved 2026-12-15"));
        assert_eq!(n.stops.iter().map(|s| s.key.as_str()).collect::<Vec<_>>(), ["de:09162:1", "de:09162:5", "de:09174:11"]);
        assert_eq!((n.stop("de:09162:5").unwrap().rings.as_slice(), n.stop("de:09174:11").unwrap().rings.as_slice()), (&[ring("M"), ring("1")][..], &[ring("1"), ring("2")][..]));
        assert_eq!((n.places[n.stop("de:09174:11").unwrap().place as usize].as_str(), n.stop("de:09162:2").is_none()), ("Dachau", true));
        assert!(read_zones(&std::env::temp_dir(), "csv", "mvv", mvv()).is_err());
        let _: &FareNetwork = &DE.fare_networks[0];
        assert!(matches!(DE.fare_networks[0].pricing, Pricing::Zones(_)));
    }
}
