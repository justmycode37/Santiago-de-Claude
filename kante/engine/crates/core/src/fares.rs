//! Concentric-ring zone fares (`region::ZoneTariff`, MVV; `fares.bin`, [`FARES_SCHEMA`]; docs/regions.md, "Fares and passes").
//! Pays every ring from innermost to outermost called/passed stop once (border stops pick the cheaper ring; double rings count as 2;
//! cheaper of short-trip and zone ticket wins).

use crate::region::{PriceList, ShortTrip, ZoneArea, ZoneTariff};
use crate::time::{self, Date};
use anyhow::{bail, Result};
use serde::{Deserialize, Serialize};
use std::path::Path;

pub const FARES_SCHEMA: &str = "fares-v1";

/// Zone tables of all built zone networks (`fares.bin`).
#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct Fares { pub networks: Vec<NetworkStops> }

/// One network's stops sorted by registry key, plus its `SOURCE` credit string and municipality table.
#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct NetworkStops { pub network: String, pub source: String, pub stops: Vec<ZoneStop>, pub places: Vec<String> }

/// Station registry key (`"de:09162:6"`), tariff ring indices (1 or 2 for border `"M/1"`), and `places` index.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct ZoneStop { pub key: String, pub rings: Vec<u8>, pub place: u32 }

impl Fares {
    pub fn network(&self, id: &str) -> Option<&NetworkStops> { self.networks.iter().find(|n| n.network == id) }
}
impl NetworkStops {
    pub fn stop(&self, key: &str) -> Option<&ZoneStop> { self.stops.binary_search_by(|s| s.key.as_str().cmp(key)).ok().map(|i| &self.stops[i]) }
}

/// Reads an `"mvv-zones"` folder (`*.csv` with `Globale ID`, `Tarifzone TSR`, `Gemeindegebiet` + optional `SOURCE`).
/// Invalid rows are recorded in `skipped`; duplicate keys merge their ring sets.
pub fn read_zones(dir: &Path, format: &str, network: &str, tariff: &ZoneTariff) -> Result<(NetworkStops, Vec<String>)> {
    if format != "mvv-zones" { bail!("{network}: no reader for fare zones of format {format:?}"); }
    let mut files: Vec<_> = std::fs::read_dir(dir)?.filter_map(|e| e.ok().map(|e| e.path())).filter(|p| p.extension().is_some_and(|x| x == "csv")).collect();
    files.sort();
    let [file] = files.as_slice() else { bail!("{}: one CSV file expected, {} found", dir.display(), files.len()); };
    let source = std::fs::read_to_string(dir.join("SOURCE")).map(|t| t.trim().to_string()).unwrap_or_default();
    let (mut out, mut skipped, rows) = (NetworkStops { network: network.into(), source, ..Default::default() }, Vec::new(), crate::holidays::read_table(file)?);
    if rows.first().is_some_and(|r| !["Globale ID", "Tarifzone TSR", "Gemeindegebiet"].iter().all(|c| r.iter().any(|(k, _)| k == c))) {
        bail!("{}: not the columns of MVV's zones (Globale ID, Tarifzone TSR, Gemeindegebiet)", file.display());
    }
    let mut stops = Vec::with_capacity(rows.len());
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

/// Rings paid (`inner..=outer`, indices into `tariff.rings`) and total counted `zones`.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Paid { pub inner: u8, pub outer: u8, pub zones: u32 }

/// Minimum zone span over all border-stop ring choices; `None` if `calls` is empty.
pub fn paid(tariff: &ZoneTariff, calls: &[&[u8]]) -> Option<Paid> {
    let weight = |r: u8| if tariff.double.contains(&tariff.rings[r as usize]) { 2 } else { 1 };
    let count = |inner: u8, outer: u8| -> u32 {
        let all: u32 = (inner..=outer).map(weight).sum();
        if inner == outer && tariff.double_alone.contains(&tariff.rings[inner as usize]) { all.max(2) } else { all }
    };
    let fixed: Vec<u8> = calls.iter().filter(|c| c.len() == 1).map(|c| c[0]).collect();
    let span = |it: &mut dyn Iterator<Item = u8>| it.fold(None, |acc: Option<(u8, u8)>, r| Some(acc.map_or((r, r), |(a, b)| (a.min(r), b.max(r)))));
    let fixed_span = span(&mut fixed.iter().copied());
    let mut open: Vec<&[u8]> = Vec::new();
    for c in calls.iter().filter(|c| c.len() > 1) {
        if !fixed_span.is_some_and(|(a, b)| c.iter().any(|r| (a..=b).contains(r))) && !open.contains(c) { open.push(c); }
    }
    if open.len() > 16 { return None; }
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

/// Active price list on `day` (latest with `from <= day`), or `None` before the first.
pub fn price_list(tariff: &ZoneTariff, day: Date) -> Option<&'static PriceList> {
    tariff.prices.iter().rev().find(|p| time::parse_date(p.from).is_some_and(|from| from <= day))
}

/// Price in cents for `zones` zones over `seconds` duration, or `None` if exceeding ticket validity.
pub fn price(list: &PriceList, zones: u32, seconds: i64) -> Option<u32> {
    let hours = list.hours.iter().rev().find(|(from, _)| *from <= zones).map(|&(_, h)| h)?;
    (seconds <= hours as i64 * 3600).then(|| list.cents[(zones.max(1) as usize).min(list.cents.len()) - 1])
}

/// One ride to price, with `(registry_key, station_name)` for every called/passed station from board to alight.
pub struct Ride<'a> { pub mode: crate::Mode, pub route_type: u16, pub category: &'a str, pub line: &'a str, pub stations: Vec<(&'a str, &'a str)> }

/// Priced journey (`cents`, `product`, human ring label `"M–2"` or `""` for short trip, `zone_count`, `list`).
#[derive(Debug)]
pub struct Quote { pub cents: u32, pub product: &'static str, pub zones: String, pub zone_count: u32, pub list: &'static PriceList }

/// Prices `rides` from `start` to `end` (timetable-day seconds since 1970-01-01).
/// Missing stops fall back to [`ZoneArea`] (ring or border); fails unless all area interpretations agree on price/product/zones.
pub fn quote(name: &str, tariff: &ZoneTariff, stops: &NetworkStops, rides: &[Ride], start: i64, end: i64) -> Result<Quote, String> {
    let (mut readings, mut unsure): (Vec<Vec<ZoneStop>>, Vec<(String, &ZoneArea)>) = (Vec::new(), Vec::new());
    for r in rides {
        if !tariff.trips.takes(r.mode, r.route_type, r.category) {
            return Err(format!("{name}: its tickets do not hold on {} {}", r.category, r.line));
        }
        for (key, station) in &r.stations {
            if let Some(s) = stops.stop(key) { readings.push(vec![s.clone()]); continue; }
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
    match (short, zoned) { (Some(s), Ok(z)) => Ok(if s.cents < z.cents { s } else { z }), (Some(s), Err(_)) => Ok(s), (None, z) => z }
}

fn short_trip(rule: &ShortTrip, stops: &NetworkStops, rides: &[Ride], calls: &[&ZoneStop], seconds: i64) -> bool {
    if seconds > rule.minutes as i64 * 60 { return false; }
    let fast = |r: &Ride| rule.fast_modes.contains(&r.mode) || (r.mode == crate::Mode::Bus && rule.fast_lines.iter().any(|p| r.line.starts_with(p)));
    if let (Some(except), [ride]) = (rule.town_bus_except, rides) {
        let place = calls.first().map(|s| s.place);
        if ride.mode == crate::Mode::Bus && !fast(ride) && calls.iter().all(|s| Some(s.place) == place)
            && place.and_then(|p| stops.places.get(p as usize)).is_some_and(|p| !except.contains(&p.as_str()))
        { return true; }
    }
    let after = |r: &Ride| r.stations.len().saturating_sub(1) as u32;
    rides.iter().map(after).sum::<u32>() <= rule.stops && rides.iter().filter(|r| fast(r)).map(after).sum::<u32>() <= rule.fast_stops
}

/// Human-readable paid ring span (`"M–2"`, `"3–4"`, `"M"`).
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
        let (day, short) = (time::parse_date("2027-03-01").unwrap() as i64 * 86_400 + 8 * 3600, Ok((210, "short trip", String::new())));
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
        ] { assert_eq!(pr(&s1, &[rd], day, min).unwrap().1, "single ticket"); }

        // Missing station in München read by its ZoneArea (M or M/1).
        let s2 = mk_stops(&["München", "Ottobrunn"], &[("de:09162:1", "M", 0), ("de:09162:5", "M/1", 0), ("de:09184:2235", "M/1", 1), ("de:09184:3000", "1", 1), ("de:09184:4000", "2", 1)]);
        let cw = "de:09162:1063";
        let journey = [r(Rail, "S3", &["de:09162:1", "de:09162:5"]), r(Metro, "U5", &["de:09162:5", cw]), r(Bus, "210", &[cw, "de:09184:2235", "de:09184:2235", "de:09184:2235"])];
        assert_eq!((pr(&s2, &journey, day, 40), pr(&s2, &[r(Bus, "55", &[cw, "de:09162:1"])], day, 10)), (Ok((420, "single ticket", "M".into())), short));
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
