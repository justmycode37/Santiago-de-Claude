//! Writes a release's files for the browser from what `kante build` made.
use crate::{base, ground::cut};
use anyhow::{ensure, Context, Result};
use kante_answer::file;
use kante_core::*;
use rayon::prelude::*;
use std::path::Path;
use std::sync::{
    atomic::{AtomicU64, Ordering::Relaxed},
    Mutex,
};

/// `app`: the engine as the server loads it. `links`: what it made its footpaths from. `stamp`: of what no other
/// fingerprint tells of (the places). In `out` come `release.json` and, in a folder of the release's name, its files.
pub fn pack(
    app: &kante_answer::App,
    links: &LinkData,
    index: &kante_search::SearchIndex,
    metadata: &kante_answer::pb::Meta,
    stamp: u64,
    out: &Path,
) -> Result<()> {
    ensure!(!out.exists() || out.read_dir()?.next().is_none(), "{} is not empty", out.display());
    let make = |format| pack_version(app, links, index, metadata, stamp, out, format);
    // Publish both generations atomically. Installed clients ignore the nested header.
    let mut header = make(3)?;
    header["v4"] = make(crate::FORMAT)?;
    let staging = out.join("release.json.part");
    std::fs::write(&staging, header.to_string())?;
    std::fs::rename(staging, out.join("release.json"))?;
    Ok(())
}

fn pack_version(
    app: &kante_answer::App,
    links: &LinkData,
    index: &kante_search::SearchIndex,
    metadata: &kante_answer::pb::Meta,
    stamp: u64,
    out: &Path,
    format: u32,
) -> Result<serde_json::Value> {
    let (tt, walk) = (&*app.tt, app.walk.as_ref().context("no walking network")?);
    let legacy = format == 3;
    let trips = tt.trips_fingerprint();
    // Of the data, not of the moment: the same data makes the same files.
    let release = [
        format.into(),
        // Include every index revision in the immutable file URLs.
        0x6b696e647301, // kinds v1
        0x7479706501,   // typeahead v1
        stamp,
        links.graph,
        links.slopes,
        attrs_fingerprint(&walk.graph().attrs),
        app.shapes.as_ref().map_or(0, |s| s.timetable),
    ]
    .into_iter()
    .fold(util::Fnv(trips), |mut h, v| {
        h.mix(v);
        h
    })
    .0
    .max(1);
    let dir = out.join(format!("{release:016x}"));
    let sizes = Mutex::new(std::collections::BTreeMap::<String, (usize, u64)>::new());
    let save = |name: &str, data: Vec<u8>| -> Result<()> {
        let path = dir.join(format!("{name}.bin"));
        std::fs::create_dir_all(path.parent().unwrap())?;
        std::fs::write(path, &data)?;
        let mut sizes = sizes.lock().unwrap();
        let s = sizes.entry(name.split('/').next().unwrap().into()).or_default();
        *s = (s.0 + 1, s.1 + data.len() as u64);
        Ok(())
    };
    let cells = cut::cut(walk, app.doors.as_ref(), links, |cell, mut tile| {
        if !legacy {
            let detail = crate::ground::Tile {
                houses: std::mem::take(&mut tile.houses),
                rails: std::mem::take(&mut tile.rails),
                ..Default::default()
            };
            save(&ground::detail_file(cell), file::write_one(release, &detail)?)?;
        }
        save(&ground::file_of(cell), file::write_one(release, &tile)?)
    })?;
    for (name, paths) in [("few", &app.fp_few), ("step-free", &app.fp_step_free)] {
        save(&format!("footpaths/{name}"), file::write(release, |w| base::put_footpaths(w, paths))?)?;
    }
    let shapes = app.shapes.as_ref().context("no shapes")?;
    let ordered = (!legacy).then(|| shapes.reorder_for_client(tt));
    let shapes = ordered.as_ref().unwrap_or(shapes);
    shapes
        .blocks(if legacy { kante_shapes::LEGACY_BLOCK } else { kante_shapes::BLOCK })
        .enumerate()
        .collect::<Vec<_>>()
        .par_iter()
        .try_for_each(|(i, b)| save(&format!("shapes/{i}"), file::write_one(release, b)?))?;
    let mut near = index.near_tiles(!legacy, |name, near| save(name, file::write_one(release, near)?))?;
    index.kinds(&near, |name, tile| save(name, file::write_one(release, &tile)?))?;
    let mut text = index.shards(tt, |key, shard| save(&format!("search/{key}"), file::write_one(release, shard)?))?;
    crate::suggest::build(app, index, &mut text, |name, page| save(name, file::write_one(release, page)?))?;
    let split = std::mem::take(&mut near.split);
    let map = base::Map {
        cells,
        lifts: walk.lifts(),
        walk_bbox: app.walk_bbox,
        walks_abroad: app.walks_abroad,
        trips,
        near: Some(near),
        text: Some(text),
    };
    save(
        "base",
        file::write(release, |w| {
            file::put(w, &map)?;
            base::put_timetable(w, tt)?;
            base::put_links(w, links)?;
            base::put_footpaths(w, &app.fp_normal)?;
            base::put_shapes(w, shapes)?;
            if !legacy {
                file::put(w, &(app.router.bounds(), split))?;
            }
            Ok(())
        })?,
    )?;
    let total = AtomicU64::new(0);
    for (name, (n, bytes)) in sizes.into_inner().unwrap() {
        total.fetch_add(bytes, Relaxed);
        eprintln!("{name:>10}: {n:>6} files, {:>7.1} MB", bytes as f64 / 1e6);
    }
    let release = format!("{release:016x}");
    std::fs::write(dir.join("meta.pb"), prost::Message::encode_to_vec(metadata))?;
    eprintln!("release {release}, {:.1} MB", total.load(Relaxed) as f64 / 1e6);
    Ok(serde_json::json!({"format":format, "release":release, "trips":format!("{trips:016x}"),
        "feed":tt.feed_version, "from":time::fmt_date(tt.start_date), "to":time::fmt_date(tt.end_date())}))
}
