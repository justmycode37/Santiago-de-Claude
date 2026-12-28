//! The links of before December 2026, "#r=…": both ends with their names and a time, and of the rides only a sum that nothing can be found by any more.
use super::{End, Trip, Via, MOST_VIAS};

fn text(s: &str) -> Option<String> {
    let (mut out, mut b) = (Vec::new(), s.bytes());
    while let Some(c) = b.next() {
        out.push(match c {
            b'+' => b' ',
            b'%' => {
                let mut half = || char::from(b.next()?).to_digit(16);
                (half()? * 16 + half()?) as u8
            }
            c => c,
        });
    }
    String::from_utf8(out).ok()
}
fn end(title: &str, id: &str, lon: &str, lat: &str) -> Option<End> {
    let degrees = |s: &str, most: f64| s.parse().ok().filter(|v: &f64| v.abs() <= most);
    Some(End {
        id: text(id).filter(|id| id.starts_with("st:")),
        lat: Some(degrees(lat, 90.0)?),
        lon: Some(degrees(lon, 180.0)?),
        title: Some(text(title)?).filter(|t| !t.trim().is_empty()),
    })
}

pub fn read(link: &str) -> Option<Trip> {
    // (some messengers write "~" as "%7E")
    let whole = if link.contains('~') { link.into() } else { link.replace("%7E", "~").replace("%7e", "~") };
    let mut f: Vec<&str> = whole.split('~').collect();
    // Eleven, and five for each via; one more is the station of the start.
    let from_id = if f.len() >= 12 && f.len() % 5 == 2 { f.remove(7) } else { "" };
    if f.len() % 5 != 1 || !(11..=11 + 5 * MOST_VIAS).contains(&f.len()) {
        return None;
    }
    let (arrive_by, at) = match f[0].strip_prefix('d') {
        Some(at) => (false, at),
        None => (true, f[0].strip_prefix('a')?),
    };
    let via = f[11..]
        .chunks(5)
        .map(|v| Some(Via { end: end(v[0], v[1], v[3], v[4])?, stay: u32::from_str_radix(v[2], 36).ok()? }));
    Some(Trip {
        from: end(f[2], from_id, f[7], f[8])?,
        to: end(f[4], f[6], f[9], f[10])?,
        via: via.collect::<Option<_>>()?,
        rides: None,
        at: u32::from_str_radix(at, 36).ok()?,
        arrive_by,
    })
}
