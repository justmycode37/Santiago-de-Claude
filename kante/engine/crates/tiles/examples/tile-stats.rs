//! What a platform tile store holds, for docs/dach/tiles.md:
//!
//! ```text
//! cargo run --release -p kante-tiles --example tile-stats -- STORE [--dump OUT.jsonl] [--at LAT,LON[,NAME]]… [--compress] [--files DIR]
//! ```
//!
//! Prints the sizes of its tiles (median, p95, largest; as they are, gzip, brotli), the tiles that hold the places
//! given with `--at`, with `--compress` what compressing each tile per request would cost (brotli and gzip at a few
//! levels, in µs a tile), with `--dump` writes every station as a line of JSON (for comparing with the app's
//! platforms.js), and with `--files` writes the tiles as a file each (to compare with the one store).

use kante_tiles::platforms::{PlatformTile, ZOOM};
use kante_tiles::Store;
use prost::Message;
use std::io::Write;
use std::time::Instant;

fn pct(v: &mut [usize], p: f64) -> usize {
    v.sort_unstable();
    if v.is_empty() {
        return 0;
    }
    v[((v.len() - 1) as f64 * p).round() as usize]
}

fn main() -> anyhow::Result<()> {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let store = Store::open(std::path::Path::new(&args[0]))?;
    let h = store.head();
    println!("{} {} z{} {} tiles; {}", h.kind, h.format, h.zoom, store.len(), h.path());
    println!("total kB: raw {} gzip {} brotli {}; counts {:?}", h.raw_bytes / 1000, h.gzip_bytes / 1000, h.brotli_bytes / 1000, h.counts);
    let tiles: Vec<(u32, u32)> = (0..store.len()).map(|i| store.key(i)).collect();
    for (name, f) in [("raw", 0usize), ("gzip", 1), ("brotli", 2)] {
        let mut v: Vec<usize> = tiles.iter().map(|&(x, y)| store.get(x, y).map(|t| [t.raw.len(), t.gzip.len(), t.brotli.len()][f]).unwrap()).collect();
        let (p50, p95, max) = (pct(&mut v, 0.5), pct(&mut v, 0.95), *v.iter().max().unwrap_or(&0));
        println!("{name}: median {p50} B, p95 {p95} B, largest {max} B");
    }
    let mut i = 1;
    while i < args.len() {
        match args[i].as_str() {
            "--at" => {
                let p: Vec<&str> = args[i + 1].split(',').collect();
                let (lat, lon) = (p[0].parse::<f64>()?, p[1].parse::<f64>()?);
                let (x, y) = kante_tiles::tile_of((lat * 1e7).round() as i32, (lon * 1e7).round() as i32, ZOOM);
                match store.get(x, y) {
                    Some(t) => {
                        let tile = PlatformTile::decode(t.raw)?;
                        let q: usize = tile.stations.iter().map(|s| s.edges.len()).sum();
                        println!("{} {ZOOM}/{x}/{y}: {} stations, {q} boarding points; raw {} B, gzip {} B, brotli {} B", p.get(2).unwrap_or(&""), tile.stations.len(), t.raw.len(), t.gzip.len(), t.brotli.len());
                    }
                    None => println!("{} {ZOOM}/{x}/{y}: empty", p.get(2).unwrap_or(&"")),
                }
                i += 2;
            }
            "--dump" => {
                let mut out = std::io::BufWriter::new(std::fs::File::create(&args[i + 1])?);
                for &(x, y) in &tiles {
                    for s in PlatformTile::decode(store.get(x, y).unwrap().raw)?.stations {
                        let pos = |c: Option<kante_tiles::platforms::Coord>| c.map(|c| [c.lon_e7 as f64 / 1e7, c.lat_e7 as f64 / 1e7]);
                        let quays: Vec<_> = s
                            .edges
                            .iter()
                            .map(|q| {
                                serde_json::json!({"id": q.id, "sloid": q.sloid, "label": q.label, "sectors": q.sectors, "ll": pos(q.pos), "bearing": q.bearing,
                                    "level": q.level, "precision": q.precision, "source": q.source, "modes": q.modes})
                            })
                            .collect();
                        let line = serde_json::json!({"tile": [x, y], "id": s.id, "name": s.name, "ll": pos(s.pos), "modes": s.modes, "quays": quays});
                        writeln!(out, "{line}")?;
                    }
                }
                i += 2;
            }
            "--files" => {
                // the other way to keep them: a file per tile and encoding, as a static file server would want them
                let dir = std::path::PathBuf::from(&args[i + 1]);
                let t = Instant::now();
                for &(x, y) in &tiles {
                    let tile = store.get(x, y).unwrap();
                    let d = dir.join(ZOOM.to_string()).join(x.to_string());
                    std::fs::create_dir_all(&d)?;
                    for (ext, b) in [("pf1", tile.raw), ("pf1.gz", tile.gzip), ("pf1.br", tile.brotli)] {
                        std::fs::write(d.join(format!("{y}.{ext}")), b)?;
                    }
                }
                println!("wrote {} files in {:.2} s", tiles.len() * 3, t.elapsed().as_secs_f64());
                i += 2;
            }
            "--compress" => {
                let raws: Vec<&[u8]> = tiles.iter().map(|&(x, y)| store.get(x, y).unwrap().raw).collect();
                for q in [1u32, 4, 5, 9, 11] {
                    let t = Instant::now();
                    let mut n = 0;
                    for r in &raws {
                        let mut w = brotli::CompressorWriter::new(Vec::new(), 4096, q, 22);
                        w.write_all(r)?;
                        w.flush()?;
                        n += w.into_inner().len();
                    }
                    println!("brotli q{q}: {} kB, {:.0} µs a tile", n / 1000, t.elapsed().as_secs_f64() * 1e6 / raws.len() as f64);
                }
                for l in [1u32, 6, 9] {
                    let t = Instant::now();
                    let mut n = 0;
                    for r in &raws {
                        let mut e = flate2::write::GzEncoder::new(Vec::new(), flate2::Compression::new(l));
                        e.write_all(r)?;
                        n += e.finish()?.len();
                    }
                    println!("gzip {l}: {} kB, {:.0} µs a tile", n / 1000, t.elapsed().as_secs_f64() * 1e6 / raws.len() as f64);
                }
                i += 1;
            }
            a => anyhow::bail!("unexpected {a}"),
        }
    }
    Ok(())
}
