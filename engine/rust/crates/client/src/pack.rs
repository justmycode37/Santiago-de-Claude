//! Writes a release's files for the browser from what `kante build` made.
use crate::base;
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
    let (tt, walk) = (&*app.tt, app.walk.as_ref().context("no walking network")?);
    ensure!(!out.exists() || out.read_dir()?.next().is_none(), "{} is not empty", out.display());
    let trips = tt.trips_fingerprint();
    // Of the data, not of the moment: the same data makes the same files.
    let release = [
        crate::FORMAT.into(),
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
    let (cells, stop_edges, hours_str) = kante_walk::tiled::build_tiles(
        walk,
        app.doors.as_ref().map(|d| &d.doors),
        links,
        |tid, wt| {
            let enc = wt.encode();
            save(
                &ground::walk_file(tid),
                file::write_v4(release, |w| {
                    w.put_u32(enc.len() as u32)?;
                    w.put_bytes(&enc)
                })?,
            )
        },
        |tid, dt| {
            let enc = dt.encode();
            save(
                &ground::detail_file(tid),
                file::write_v4(release, |w| {
                    w.put_u32(enc.len() as u32)?;
                    w.put_bytes(&enc)
                })?,
            )
        },
    )?;
    for (name, paths) in [("few", &app.fp_few), ("step-free", &app.fp_step_free)] {
        save(&format!("footpaths/{name}"), file::write_v4(release, |w| base::put_footpaths(w, paths))?)?;
    }
    let raw_shapes = app.shapes.as_ref().context("no shapes")?;
    let shapes = raw_shapes.reorder_for_client(tt);
    shapes
        .blocks()
        .enumerate()
        .collect::<Vec<_>>()
        .par_iter()
        .try_for_each(|(i, b)| save(&format!("shapes/{i}"), file::write_v4(release, |w| base::put_shape_block(w, b))?))?;
    let queue = Mutex::new(Vec::new());
    let near = index.near(|name, near| {
        let encoded = near.encode_compact();
        queue.lock().unwrap().push((name.to_owned(), file::write_v4(release, |w| {
            w.put_u32(encoded.len() as u32)?;
            w.put_bytes(&encoded)
        })?));
        Ok(())
    })?;
    for (name, data) in queue.into_inner().unwrap() {
        save(&name, data)?;
    }
    index.kinds(&near, |name, tile| save(name, file::write_one(release, &tile)?))?;
    let mut text = index.shards(tt, |key, shard| save(&format!("search/{key}"), file::write_one(release, shard)?))?;
    crate::suggest::build(app, index, &mut text, |name, page| save(name, file::write_one(release, page)?))?;
    let bounds = app.router.export_bounds_with_ch(&[&app.fp_normal, &app.fp_few, &app.fp_step_free]);
    let map = base::Map {
        cells,
        lifts: walk.lifts(),
        hours_str,
        walk_bbox: app.walk_bbox,
        walks_abroad: app.walks_abroad,
        trips,
        near: Some(near),
        text: Some(text),
    };
    save(
        "base",
        file::write_v4(release, |w| {
            file::put(w, &map)?;
            base::put_timetable(w, tt)?;
            base::put_bounds(w, &bounds)?;
            base::put_links(w, links, &stop_edges)?;
            base::put_footpaths(w, &app.fp_normal)?;
            base::put_shapes(w, &shapes)
        })?,
    )?;
    let total = AtomicU64::new(0);
    for (name, (n, bytes)) in sizes.into_inner().unwrap() {
        total.fetch_add(bytes, Relaxed);
        eprintln!("{name:>10}: {n:>6} files, {:>7.1} MB", bytes as f64 / 1e6);
    }
    let release = format!("{release:016x}");
    std::fs::write(dir.join("meta.pb"), prost::Message::encode_to_vec(metadata))?;
    let staging = out.join("release.json.part");
    std::fs::write(&staging, format!("{{\"format\":{},\"release\":\"{release}\",\"trips\":\"{trips:016x}\",\"feed\":{:?},\"from\":\"{}\",\"to\":\"{}\"}}\n",
        crate::FORMAT, tt.feed_version, time::fmt_date(tt.start_date), time::fmt_date(tt.end_date())))?;
    std::fs::rename(staging, out.join("release.json"))?;
    eprintln!("release {release}, {:.1} MB", total.load(Relaxed) as f64 / 1e6);
    Ok(())
}
