//! Reads a register through `kante_link::register` and says what it holds:
//! `cargo run --release -p kante-link --example register_check -- swiss|bev|hkde ZIP [STREET NUMBER POSTCODE_OR_TOWN]...`
use kante_link::register::{for_each_of, Kind};

#[global_allocator]
static A: kante_core::mem::CountingAlloc = kante_core::mem::CountingAlloc;

fn main() -> anyhow::Result<()> {
    let a: Vec<String> = std::env::args().collect();
    let kind = match a[1].as_str() {
        "swiss" => Kind::Swiss,
        "bev" => Kind::Bev,
        _ => Kind::HkDe,
    };
    let want: Vec<&[String]> = a[3..].chunks(3).collect();
    let t = std::time::Instant::now();
    let (mut n, mut no_pc, mut states) = (0usize, 0usize, std::collections::BTreeMap::<String, usize>::new());
    let r = for_each_of(kind, std::path::Path::new(&a[2]), None, |r| {
        n += 1;
        no_pc += r.postcode.is_empty() as usize;
        *states.entry(r.state.to_string()).or_default() += 1;
        if n <= 2 {
            println!("{:?}", r);
        }
        for w in &want {
            if r.street == w[0] && r.number == w[1] && (r.postcode == w[2] || r.locality.contains(w[2].as_str()) || r.municipality.contains(w[2].as_str())) {
                println!("  {} {}, {} {} ({}; {}): {:.6} {:.6}", r.street, r.number, r.postcode, r.locality, r.municipality, r.district, r.pos.lat_deg(), r.pos.lon_deg());
            }
        }
    });
    println!("{:?} rows handed on: {n}, without postcode {no_pc}; states {states:?}; {:.1} s; peak heap {:.0} MB", r.as_ref().map_err(|e| e.to_string()), t.elapsed().as_secs_f64(), kante_core::mem::mb(kante_core::mem::heap_peak()));
    Ok(())
}
