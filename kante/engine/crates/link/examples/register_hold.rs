//! What the doors step holds of the registers it is given, measured with the counting allocator:
//! - before: every address read into one `Vec<Address>` (as `server/src/build.rs` did), the tiles' index into it
//!   (`doors::build_tiled`'s `tile_reg`, a `usize` per address and tile) and the largest tile's `placed` slots;
//! - after: the addresses sorted into the tiles' temporary files as they are read (`register_tiles`), then one tile's
//!   taken back at a time (with its `placed` slots), as `doors::build_tiled_from` does.
//!
//! The tiles are the doors step's default (`TileSpec::default()`, 1° × 1.5°), all of those over Switzerland, Germany
//! and Austria counted as the buildings' tiles.
//! `cargo run --release -p kante-link --example register_hold -- bev|hkde|ch ZIP [bev|hkde|ch ZIP]...`
use kante_core::mem::{heap, heap_peak, mb, reset_peak};
use kante_link::register::{read_of, tile_of, Address, Kind};
use kante_link::register_tiles::RegisterTiles;
use kante_osm::buildings::TileSpec;

#[global_allocator]
static A: kante_core::mem::CountingAlloc = kante_core::mem::CountingAlloc;

type Slot<'a> = Option<(u32, (f64, f64), &'a str, Vec<kante_core::walk::DoorAttach>)>;

fn main() -> anyhow::Result<()> {
    let a: Vec<String> = std::env::args().collect();
    let files: Vec<(Kind, std::path::PathBuf)> = a[1..]
        .chunks(2)
        .map(|p| (match p[0].as_str() { "bev" => Kind::Bev, "ch" => Kind::Swiss, _ => Kind::HkDe }, p[1].clone().into()))
        .collect();
    let spec = TileSpec::default();
    let (dlat, dlon) = spec.size.unwrap();
    // every tile over 45°–56° N, 5°–18° E
    let keys: Vec<(i32, i32)> = (50_000_000 / dlon..=180_000_000 / dlon).flat_map(|x| (450_000_000 / dlat..=560_000_000 / dlat).map(move |y| (x, y))).collect();

    // ---- before
    let t = std::time::Instant::now();
    let base = heap();
    reset_peak();
    let mut all: Vec<Address> = Vec::new();
    for (kind, path) in &files {
        let mut more = read_of(*kind, path, None)?;
        all.append(&mut more);
        println!("{:>10} addresses after {} ({:.0} MB held)", all.len(), path.display(), mb(heap() - base));
    }
    let held = heap() - base;
    let labels: usize = all.iter().map(|a| a.label.capacity()).sum();
    let mut touched = Vec::new();
    let mut per_tile: std::collections::BTreeMap<(i32, i32), usize> = Default::default();
    for x in &all {
        spec.touched_by(&kante_core::geo::BBox { min: x.pos, max: x.pos }, &mut touched);
        for k in &touched {
            *per_tile.entry(*k).or_default() += 1;
        }
    }
    let index: usize = per_tile.values().sum();
    let (big_key, big) = per_tile.iter().max_by_key(|e| e.1).map(|(k, v)| (*k, *v)).unwrap_or_default();
    let slot = std::mem::size_of::<Slot>();
    println!(
        "before: {} addresses, {:.0} MB held ({:.1} B each: {} struct, {:.1} label); tile index {:.0} MB ({} entries); \
         largest tile {:?} {} addresses, its slots {:.0} MB; read in {:.0} s, peak {:.0} MB",
        all.len(),
        mb(held),
        held as f64 / all.len() as f64,
        std::mem::size_of::<Address>(),
        labels as f64 / all.len() as f64,
        mb(index * std::mem::size_of::<usize>()),
        index,
        big_key,
        big,
        mb(big * slot),
        t.elapsed().as_secs_f64(),
        mb(heap_peak() - base)
    );
    let before = held + index * std::mem::size_of::<usize>() + big * slot;
    drop(all);

    // ---- after
    let t = std::time::Instant::now();
    let base = heap();
    reset_peak();
    let mut tiles = RegisterTiles::new(spec, &keys);
    for (kind, path) in &files {
        tile_of(*kind, path, None, &mut tiles)?;
    }
    let writing = heap() - base;
    let read_peak = heap_peak() - base;
    let mut most = 0usize;
    for k in &keys {
        let v = tiles.take(*k)?;
        let held = v.capacity() * std::mem::size_of::<Address>() + v.iter().map(|a| a.label.capacity()).sum::<usize>() + v.len() * slot;
        most = most.max(held);
    }
    println!(
        "after: {} addresses into the tiles' files in {:.0} s, {:.0} MB held while reading ({:.0} MB peak over the readers); \
         the largest tile taken back with its slots {:.0} MB",
        tiles.len(),
        t.elapsed().as_secs_f64(),
        mb(writing),
        mb(read_peak),
        mb(most)
    );
    println!("the doors step's register memory: before {:.0} MB, after {:.0} MB", mb(before), mb(writing.max(read_peak) + most));
    Ok(())
}
