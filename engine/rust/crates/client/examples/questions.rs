//! Made-up questions for `memory.rs`, by kind, without a server: the same ones each time for the same seed.
//!   cargo run --release -p kante-client --example questions -- BASE OUT [n=200] [seed=1] [day=2027-01-11] [KIND] [TOWNS]
//! BASE: the file `base.bin`. OUT: a line each of the method and its request in hex, and OUT.kinds the kind of each.
//! TOWNS: names of stations, separated by "|", in place of those all over the country.
use kante_answer::pb;
use kante_client::base;
use kante_core::{time, LatLon};
use prost::Message;

const TOWNS: &str = "Zürich HB|Bern|Basel SBB|Genève|Lausanne|Luzern|Winterthur|St. Gallen|Lugano|Biel/Bienne|Thun|Köniz|\
Fribourg/Freiburg|Schaffhausen|Chur|Neuchâtel|Sion|Zug|Olten|Aarau|Baden|Interlaken Ost|Zermatt|Davos Platz|St. Moritz|Bellinzona|\
Locarno|Brig|Montreux|Vevey|Nyon|Solothurn|Langenthal|Burgdorf|Schwyz|Andermatt|Appenzell|Glarus|Scuol-Tarasp|Poschiavo|\
Grindelwald|Gstaad|Payerne|Martigny|La Chaux-de-Fonds|Porrentruy|Liestal|Zürich Oerlikon|Uster|Langnau i.E.";
/// The largest: from an address in one to an address in another.
const CITIES: &str = "Zürich HB|Bern|Basel SBB|Genève|Lausanne|Luzern|Winterthur";
/// Most of them trips; `city`: across the largest, `far`: 45 minutes on foot at both ends.
const KINDS: [&str; 14] = [
    "stations",
    "address",
    "address",
    "city",
    "city",
    "far",
    "free",
    "few",
    "via",
    "arrive",
    "walk",
    "reach",
    "departures",
    "reverse",
];

struct Rng(u64);
impl Rng {
    fn next(&mut self) -> f64 {
        self.0 = self.0.wrapping_add(0x9e37_79b9_7f4a_7c15);
        let mut z = self.0;
        z = (z ^ (z >> 30)).wrapping_mul(0xbf58_476d_1ce4_e5b9);
        z = (z ^ (z >> 27)).wrapping_mul(0x94d0_49bb_1331_11eb);
        ((z ^ (z >> 31)) >> 11) as f64 / (1u64 << 53) as f64
    }
    fn of<'a, T>(&mut self, v: &'a [T]) -> &'a T {
        &v[(self.next() * v.len() as f64) as usize]
    }
}

fn main() -> anyhow::Result<()> {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let arg = |i: usize, or: &str| args.get(i).filter(|s| !s.is_empty()).cloned().unwrap_or(or.into());
    let tt = base::read(&std::fs::read(&args[0])?)?.1.tt;
    let (n, mut r): (usize, _) = (arg(2, "200").parse()?, Rng(arg(3, "1").parse()?));
    let day: Vec<u32> = arg(4, "2027-01-11").split('-').map(|x| x.parse().unwrap()).collect();
    let midnight = time::to_unix(time::date_from_ymd(day[0] as i32, day[1], day[2]).unwrap(), 0);
    let find = |names: &str| -> Vec<(String, LatLon)> {
        names
            .split('|')
            .map(|name| {
                let s = tt.stations.iter().filter(|s| s.name == name).max_by_key(|s| s.weight);
                let s = s.unwrap_or_else(|| panic!("no station {name}"));
                (format!("st:{}", s.gtfs_id), s.pos)
            })
            .collect()
    };
    let (towns, cities) = (find(&arg(6, TOWNS)), find(&arg(6, CITIES)));
    let coord = |p: LatLon| Some(pb::Coord { lat_e7: p.lat, lon_e7: p.lon });
    let near = |r: &mut Rng, p: LatLon, m: f64| LatLon {
        lat: p.lat + ((r.next() - 0.5) * m * 180.) as i32,
        lon: p.lon + ((r.next() - 0.5) * m * 260.) as i32,
    };
    let (mut out, mut kinds) = (String::new(), String::new());
    for i in 0..n {
        let kind = arg(5, "");
        let kind = if kind.is_empty() { KINDS[i % KINDS.len()] } else { &kind };
        let time = Some((midnight + (r.next() * 2.) as i64 * 86400 + ((5. + r.next() * 18.) * 3600.) as i64) as u32);
        let from = if matches!(kind, "city" | "far") { &cities } else { &towns };
        let (a, mut b) = (r.of(from).clone(), r.of(from).clone());
        while b.0 == a.0 && from.len() > 1 {
            b = r.of(from).clone();
        }
        let place = |p: LatLon| pb::PlaceRef { pos: coord(p), ..Default::default() };
        let mut o = pb::PlanOptions {
            walk_speed: (r.next() < 0.3).then(|| *r.of(&[0.8, 1.306, 1.6])),
            hills: *r.of(&[0, 0, 1, 2, 3]),
            flatter_changes: (r.next() < 0.3).then_some(true),
            transfer_margin_s: (r.next() < 0.3).then(|| *r.of(&[0, 120, 300])),
            max_walk_min: (r.next() < 0.4).then(|| *r.of(&[10., 15., 30.])),
            ..Default::default()
        };
        match kind {
            "far" => o.max_walk_min = Some(45.),
            "free" => (o.wheelchair, o.stairs, o.escalators) = (Some(r.next() < 0.6), 3, Some(false)),
            "few" => o.stairs = 2,
            _ => {}
        }
        let (method, m) = match kind {
            "walk" => {
                let (p, q) = (near(&mut r, a.1, 2500.), near(&mut r, a.1, 2500.));
                let to = pb::PlaceRef { exact: r.next() < 0.2, ..place(q) };
                (
                    "PlanWalk",
                    pb::WalkRequest { from: Some(place(p)), to: Some(to), time, options: Some(o), limit_s: None }
                        .encode_to_vec(),
                )
            }
            "reach" => (
                "Reach",
                pb::ReachRequest { from: Some(place(near(&mut r, a.1, 1500.))), options: Some(o) }.encode_to_vec(),
            ),
            "departures" => {
                let at = Some(pb::departures_request::At::Station(a.0));
                (
                    "Departures",
                    pb::DeparturesRequest { at, time, limit: Some(20), ..Default::default() }.encode_to_vec(),
                )
            }
            "reverse" => (
                "Reverse",
                pb::ReverseRequest { pos: coord(near(&mut r, a.1, 2500.)), ..Default::default() }.encode_to_vec(),
            ),
            _ => {
                let end = |r: &mut Rng, (id, p): &(String, LatLon)| {
                    if kind == "stations" {
                        pb::PlaceRef { id: Some(id.clone()), ..Default::default() }
                    } else {
                        place(near(r, *p, 3000.))
                    }
                };
                let (from, to) = (end(&mut r, &a), end(&mut r, &b));
                let via = if kind == "via" {
                    vec![pb::Via { station: r.of(&towns).0.clone(), stay_s: *r.of(&[0, 600, 3600]), place: None }]
                } else {
                    Vec::new()
                };
                let choose =
                    (r.next() < 0.5).then(|| pb::Choose { less_outside: r.next() < 0.5, ..Default::default() });
                (
                    "Plan",
                    pb::PlanRequest {
                        start: Some(pb::plan_request::Start::From(from)),
                        to: Some(to),
                        time,
                        arrive_by: kind == "arrive",
                        options: Some(o),
                        via,
                        choose,
                        ..Default::default()
                    }
                    .encode_to_vec(),
                )
            }
        };
        out += method;
        out.push(' ');
        m.iter().for_each(|b| out += &format!("{b:02x}"));
        out.push('\n');
        kinds += &format!("{kind}\n");
    }
    let file = arg(1, "questions");
    std::fs::write(&file, out)?;
    Ok(std::fs::write(file + ".kinds", kinds)?)
}
