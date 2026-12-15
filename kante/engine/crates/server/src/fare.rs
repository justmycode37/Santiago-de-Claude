//! GetFare: a journey's rides priced in a tariff of zones of the region table (`kante_core::fares`), by the stops'
//! zones of `fares.bin`. The rides are the timetable's trips; the first tariff (in the table's order) that holds on
//! every trip and has a zone for every station from boarding to getting off prices the journey whole.

use crate::state::App;
use kante_core::fares::{self, Quote, Ride};
use kante_core::region::{self, FareNetwork, ZoneTariff};
use kante_core::time;

/// The most rides a request may have.
pub const MAX_RIDES: usize = 32;

/// A ride as asked: its trip, operating day ("2026-12-15"), and the calls (positions in the trip) boarded at and got
/// off at.
pub struct Asked<'a> {
    pub trip: &'a str,
    pub date: &'a str,
    pub from: u32,
    pub to: u32,
}

pub struct Priced {
    pub network: &'static FareNetwork,
    pub tariff: &'static ZoneTariff,
    pub quote: Quote,
}

/// The journey's price: `Ok(Ok(_))`; `Ok(Err(why))` where no tariff prices it (a trip not known or not running that
/// day, a trip or a station no tariff takes); `Err` for a request that is not a journey.
pub fn quote(app: &App, asked: &[Asked]) -> Result<Result<Priced, String>, String> {
    if asked.is_empty() || asked.len() > MAX_RIDES {
        return Err(format!("from 1 to {MAX_RIDES} rides, not {}", asked.len()));
    }
    let tt = &app.tt;
    let mut legs = Vec::with_capacity(asked.len());
    for a in asked {
        let date = time::parse_date(a.date).ok_or_else(|| format!("date {:?}: not YYYY-MM-DD", a.date))?;
        if a.from >= a.to {
            return Err(format!("trip {}: from_seq {} is not before to_seq {}", a.trip, a.from, a.to));
        }
        let Some(trip) = app.router.find_trip(a.trip) else { return Ok(Err(format!("unknown trip {}", a.trip))) };
        if !tt.trip_active(trip, date) {
            return Ok(Err(format!("trip {} does not run on {}", a.trip, a.date)));
        }
        let n = tt.pattern_stops(tt.trips[trip as usize].pattern).len();
        if a.to as usize >= n {
            return Err(format!("trip {} has {n} calls, not {}", a.trip, a.to + 1));
        }
        legs.push((trip, date, a.from as usize, a.to as usize));
    }
    let rides: Vec<Ride> = legs
        .iter()
        .map(|&(trip, _, from, to)| {
            let line = tt.trip_line(trip);
            let stations = tt.pattern_stops(tt.trips[trip as usize].pattern)[from..=to]
                .iter()
                .map(|&s| {
                    let st = tt.stops[s as usize].station;
                    (tt.station_key(st), tt.station_name(st))
                })
                .collect();
            Ride { mode: line.mode, route_type: line.route_type, category: tt.meta_str(line.category), line: tt.meta_str(line.name), stations }
        })
        .collect();
    let (t0, d0, from, _) = legs[0];
    let (t1, d1, _, to) = legs[legs.len() - 1];
    let start = d0 as i64 * 86_400 + tt.dep(t0, from) as i64;
    let end = d1 as i64 * 86_400 + tt.arr(t1, to) as i64;
    let Some(have) = app.fares.as_ref() else { return Ok(Err("no fare zones loaded".into())) };
    let mut why = "no tariff of zones here".to_string();
    for r in region::ALL {
        for (network, tariff) in r.zone_tariffs() {
            let Some(stops) = have.network(network.id) else { continue };
            match fares::quote(network.name, tariff, stops, &rides, start, end) {
                Ok(quote) => return Ok(Ok(Priced { network, tariff, quote })),
                Err(e) => why = e,
            }
        }
    }
    Ok(Err(why))
}
