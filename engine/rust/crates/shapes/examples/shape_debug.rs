//! Lays stops onto the network and says what came out: a few points, or a timetable pattern.
//! `cargo run --release -p kante-shapes --example shape_debug -- data tram lat,lon ... | 'pattern:14:Cornavin'`
use kante_core::{geo::LatLon, *};
use kante_shapes::{matcher::*, net};

fn main() -> anyhow::Result<()> {
    let a: Vec<String> = std::env::args().collect();
    let (data, mode) =
        (std::path::PathBuf::from(&a[1]), Mode::ALL.into_iter().find(|m| m.as_str() == a[2]).expect("mode"));
    let (n, p) = (net::load(&[data.join("raw/osm/switzerland-latest.osm.pbf")])?, profile(mode).unwrap());
    let tt: Option<Timetable> = a[3]
        .starts_with("pattern:")
        .then(|| io::load(&data.join("built/timetable.bin"), TIMETABLE_SCHEMA))
        .transpose()?;
    let (line, stops, names): (String, Vec<StopIn>, Vec<String>) = match &tt {
        Some(tt) => {
            let parts: Vec<&str> = a[3].splitn(3, ':').collect();
            let want: Vec<&str> = parts[2].split('>').collect();
            let pat = (0..tt.patterns.len() as PatternIdx)
                .find(|&q| {
                    let l = &tt.lines[tt.patterns[q as usize].line as usize];
                    let name = |s: StopIdx| &tt.stations[tt.stops[s as usize].station as usize].name;
                    l.mode == mode
                        && l.name == parts[1]
                        && tt
                            .pattern_stops(q)
                            .windows(want.len())
                            .any(|w| w.iter().zip(&want).all(|(&s, x)| name(s).contains(x)))
                })
                .expect("no such pattern");
            let st = tt.pattern_stops(pat);
            (
                parts[1].into(),
                st.iter().map(|&s| StopIn::of(&tt.stops[s as usize])).collect(),
                st.iter()
                    .map(|&s| {
                        format!(
                            "{} [{}]",
                            tt.stations[tt.stops[s as usize].station as usize].name, tt.stops[s as usize].label
                        )
                    })
                    .collect(),
            )
        }
        None => (
            std::env::var("LINE").unwrap_or_default(),
            a[3..]
                .iter()
                .map(|s| {
                    let v: Vec<f64> = s.split(',').map(|x| x.parse().unwrap()).collect();
                    StopIn { pos: LatLon::from_deg(v[0], v[1]), label: "", precision: Precision::Edge }
                })
                .collect(),
            a[3..].to_vec(),
        ),
    };
    let rel = pick_relation(&n, &p, &net::norm_ref(&line), &stops);
    println!("relation {:?}", rel.map(|r| (n.rels[r.0 as usize].id, r.1)));
    let m = match_pattern(&n, &p, &mut Scratch::new(&n), &stops, rel.map(|r| r.0));
    for (k, name) in names.iter().enumerate() {
        let (st, tag) = (
            &stops[k],
            m.hops.get(k).map_or("", |h| match *h {
                HOP_NET => "→ network",
                HOP_LINE => "→ line",
                _ => "→ STRAIGHT",
            }),
        );
        println!(
            "{k:>3} {name:<40} ({:.5},{:.5}) cands {:>2} snap {:>5.1} m {tag}",
            st.pos.lat_deg(),
            st.pos.lon_deg(),
            debug_candidates(&n, &p, st).len(),
            m.snap_m[k]
        );
    }
    if std::env::var_os("PTS").is_some() {
        for q in &m.pts {
            let l = LatLon::from_xy(q[0], q[1]);
            print!("[{:.6},{:.6}],", l.lon_deg(), l.lat_deg());
        }
        println!();
    }
    Ok(())
}
