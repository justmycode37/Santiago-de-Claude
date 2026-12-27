//! Station-to-station snapshot. The exporter and reader share a version and only
//! consume trusted builds. No raw mmap data or Rust pointers cross the wire.
use anyhow::{ensure, Context, Result};
use bincode::Options;
use flate2::{bufread::GzDecoder, write::GzEncoder, Compression};
use kante_core::{FootpathEdge, Footpaths, Schedule, ScheduledTrip, Timetable, TripTimes};
use serde::{de::DeserializeOwned, Serialize};
use std::io::{BufReader, BufWriter, Read, Write};

const MAGIC: &[u8] = b"KANTE-TRANSIT\x04";
const LIMIT: u64 = 512 << 20;

fn put(w: &mut impl Write, value: impl Serialize) -> Result<()> {
    bincode::DefaultOptions::new().serialize_into(w, &value)?;
    Ok(())
}

fn get<T: DeserializeOwned>(r: &mut impl Read) -> Result<T> {
    Ok(bincode::DefaultOptions::new()
        .with_limit(LIMIT)
        .deserialize_from(r)?)
}

// Read the length once and fill the final allocation directly. Growing large
// arrays geometrically leaves holes in WASM memory that cannot be returned.
fn array<R: Read, T>(r: &mut R, mut item: impl FnMut(&mut R) -> Result<T>) -> Result<Vec<T>> {
    let n: usize = get(r)?;
    ensure!(
        n <= LIMIT as usize / size_of::<T>(),
        "oversized snapshot array"
    );
    let mut out = Vec::with_capacity(n);
    for _ in 0..n {
        out.push(item(r)?);
    }
    Ok(out)
}

// Swiss identifiers usually differ only in the number after ".TA.".
// Preserve all other formats literally, including leading zeros.
#[derive(Default)]
pub(crate) struct TripIds {
    templates: Vec<(String, String)>,
    literal: std::collections::BTreeMap<u32, String>,
    keys: Vec<u16>,
    numbers: Vec<u16>,
}

fn parts(id: &str) -> Option<(&str, u16, &str)> {
    let (prefix, rest) = id.split_once(".TA.")?;
    let (digits, suffix) = rest.split_at(rest.bytes().take_while(u8::is_ascii_digit).count());
    if digits.len() > 1 && digits.starts_with('0') {
        return None;
    }
    Some((prefix, digits.parse().ok()?, suffix))
}

impl TripIds {
    fn encode<'a>(ids: impl Iterator<Item = &'a str>) -> Self {
        let mut table = Self::default();
        let mut keys = std::collections::HashMap::new();
        for (i, id) in ids.enumerate() {
            let pair = parts(id).and_then(|(prefix, n, suffix)| {
                let key = *keys.entry((prefix, suffix)).or_insert_with(|| {
                    if table.templates.len() >= u16::MAX as usize {
                        return u16::MAX;
                    }
                    table.templates.push((prefix.to_owned(), suffix.to_owned()));
                    (table.templates.len() - 1) as u16
                });
                (key != u16::MAX).then_some((key, n))
            });
            let (key, n) = pair.unwrap_or_else(|| {
                table.literal.insert(i as u32, id.to_owned());
                (u16::MAX, 0)
            });
            table.keys.push(key);
            table.numbers.push(n);
        }
        table
    }

    pub fn find(&self, id: &str) -> Option<u32> {
        if let Some((prefix, n, suffix)) = parts(id) {
            if let Some(key) = self
                .templates
                .iter()
                .position(|(a, b)| a == prefix && b == suffix)
            {
                return self
                    .keys
                    .iter()
                    .zip(&self.numbers)
                    .position(|(&k, &v)| k as usize == key && v == n)
                    .map(|i| i as u32);
            }
        }
        self.literal
            .iter()
            .find_map(|(&i, s)| (s == id).then_some(i))
    }

    pub fn id(&self, trip: u32) -> Result<String> {
        let i = trip as usize;
        let key = self.keys[i];
        if key == u16::MAX {
            return self.literal.get(&trip).cloned().context("missing trip ID");
        }
        let (prefix, suffix) = &self.templates[key as usize];
        Ok(format!("{prefix}.TA.{}{suffix}", self.numbers[i]))
    }
}

pub fn pack(out: impl Write, tt: &Timetable, paths: &Footpaths) -> Result<()> {
    let mut gz = GzEncoder::new(out, Compression::default());
    let mut w = BufWriter::with_capacity(65536, &mut gz);
    w.write_all(MAGIC)?;
    // Keep indices stable, omit unused metadata and rebuild the inverse
    // stop index from the forward lists in pattern order on the client.
    let mut skeleton = tt.clone();
    skeleton.trips = Default::default();
    skeleton.trip_times = Default::default();
    skeleton.times = Default::default();
    skeleton.strings = Default::default();
    skeleton.strings.push("");
    skeleton.stop_patterns.clear();
    skeleton.official_transfers.clear();
    for stop in &mut skeleton.stops {
        stop.sloid.clear();
        stop.sectors.clear();
    }
    for station in &mut skeleton.stations {
        station.pos = Default::default();
    }
    put(&mut w, skeleton)?;

    // Store like values together. Adjacent trips frequently share running
    // times and are separated by a constant interval.
    put(&mut w, tt.trips.len())?;
    for t in &tt.trips {
        put(&mut w, t.service)?;
    }
    for t in &tt.trip_times {
        put(&mut w, t.off)?;
    }
    let mut last = 0;
    for t in &tt.trip_times {
        put(&mut w, t.start.wrapping_sub(last))?;
        last = t.start;
    }
    put(&mut w, tt.times.len())?;
    last = 0;
    for &s in &tt.times {
        put(&mut w, s.wrapping_sub(last))?;
        last = s;
    }
    put(&mut w, &paths.off)?;
    put(&mut w, paths.edges.len())?;
    for e in &paths.edges {
        put(&mut w, e.to)?;
    }
    for e in &paths.edges {
        put(&mut w, e.var_m)?;
    }
    for e in &paths.edges {
        put(&mut w, e.fix_s)?;
    }

    let ids = TripIds::encode(tt.trips.iter().map(|t| tt.str(t.gtfs_id)));
    put(&mut w, ids.templates)?;
    put(&mut w, ids.literal)?;
    // Separate low and high bytes so small changes in the serial number
    // compress well, without allocating two temporary arrays on the client.
    for field in [ids.keys, ids.numbers] {
        for &v in &field {
            w.write_all(&[v as u8])?;
        }
        for &v in &field {
            w.write_all(&[(v >> 8) as u8])?;
        }
    }
    w.flush()?;
    drop(w);
    gz.finish()?;
    Ok(())
}

pub(crate) fn load(snapshot: &[u8]) -> Result<(Schedule<ScheduledTrip>, Footpaths, TripIds)> {
    let mut r = BufReader::new(GzDecoder::new(snapshot));
    let mut magic = [0; MAGIC.len()];
    r.read_exact(&mut magic)?;
    ensure!(magic == MAGIC, "unsupported transit snapshot");
    let mut tt: Schedule<ScheduledTrip> = get(&mut r)?;
    let mut trips = array(&mut r, |input| {
        Ok(ScheduledTrip {
            service: get(input)?,
            pattern: 0,
        })
    })?;
    let mut cursor = tt.stop_pattern_off.to_vec();
    tt.stop_patterns.resize(tt.pattern_stops.len(), (0, 0));
    for (p, pat) in tt.patterns.iter().enumerate() {
        let start = pat.trips_off as usize;
        for t in &mut trips[start..start + pat.n_trips as usize] {
            t.pattern = p as u32;
        }
        for i in 0..pat.n_stops {
            let s = tt.pattern_stops[pat.stops_off as usize + i as usize];
            let at = &mut cursor[s as usize];
            tt.stop_patterns[*at as usize] = (p as u32, i);
            *at += 1;
        }
    }
    tt.trips = trips.into();
    let mut times = Vec::with_capacity(tt.trips.len());
    for _ in 0..tt.trips.len() {
        times.push(TripTimes {
            off: get(&mut r)?,
            start: 0,
        });
    }
    let mut last = 0i32;
    for t in &mut times {
        last = last.wrapping_add(get(&mut r)?);
        t.start = last;
    }
    tt.trip_times = times.into();
    last = 0;
    tt.times = array(&mut r, |input| {
        last = last.wrapping_add(get(input)?);
        Ok(last)
    })?
    .into();
    let off: Vec<u32> = get(&mut r)?;
    ensure!(off.len() == tt.stops.len() + 1, "invalid transfer data");
    let mut edges = array(&mut r, |input| {
        Ok(FootpathEdge {
            to: get(input)?,
            var_m: 0,
            fix_s: 0,
        })
    })?;
    for e in &mut edges {
        e.var_m = get(&mut r)?;
    }
    for e in &mut edges {
        e.fix_s = get(&mut r)?;
    }
    let paths = Footpaths {
        off: off.into(),
        edges: edges.into(),
        ..Default::default()
    };
    let templates = get(&mut r)?;
    let literal = get(&mut r)?;
    let mut column = || -> Result<Vec<u16>> {
        let mut field = vec![0u16; tt.trips.len()];
        let mut byte = [0u8];
        for shift in [0, 8] {
            for v in &mut field {
                r.read_exact(&mut byte)?;
                *v |= (byte[0] as u16) << shift;
            }
        }
        Ok(field)
    };
    let ids = TripIds {
        templates,
        literal,
        keys: column()?,
        numbers: column()?,
    };
    ensure!(
        r.read(&mut [0])? == 0 && r.into_inner().into_inner().is_empty(),
        "trailing data"
    );
    Ok((tt, paths, ids))
}

#[test]
fn ids_preserve_format() {
    let ids = [
        "x.TA.0.z",
        "x.TA.23.z",
        "x.TA.0001.z",
        "x.TA.65536.z",
        "x.TA.12@13:25",
        "line",
        "ü.TA.9🚃",
    ];
    let table = TripIds::encode(ids.into_iter());
    for (i, id) in ids.iter().enumerate() {
        assert_eq!(table.find(id), Some(i as u32));
        assert_eq!(table.id(i as u32).unwrap(), *id);
    }
}

pub fn pack_paths(out: impl Write, feed: &str, paths: &Footpaths) -> Result<()> {
    let mut gz = GzEncoder::new(out, Compression::default());
    let mut w = BufWriter::new(&mut gz);
    put(&mut w, (feed, paths))?;
    w.flush()?;
    drop(w);
    gz.finish()?;
    Ok(())
}

#[cfg(target_arch = "wasm32")]
pub fn read_paths(data: &[u8], tt: &Schedule<ScheduledTrip>) -> Result<Footpaths> {
    let mut r = BufReader::new(GzDecoder::new(data));
    let (feed, paths): (String, Footpaths) = get(&mut r)?;
    ensure!(
        feed == tt.feed_version && paths.off.len() == tt.stops.len() + 1 && r.read(&mut [0])? == 0,
        "wrong transfer data"
    );
    Ok(paths)
}
