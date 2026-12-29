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
    index: Option<&kante_search::SearchIndex>,
    stamp: u64,
    out: &Path,
) -> Result<()> {
    let (tt, walk) = (&*app.tt, app.walk.as_ref().context("no walking network")?);
    ensure!(!out.exists() || out.read_dir()?.next().is_none(), "{} is not empty", out.display());
    let trips = tt.trips_fingerprint();
    // Of the data, not of the moment: the same data makes the same files.
    let release = [
        crate::FORMAT.into(),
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
    let cells = cut::cut(walk, app.doors.as_ref(), links, |cell, tile| {
        save(&ground::file_of(cell), file::write_one(release, &tile)?)
    })?;
    for (name, paths) in [("few", &app.fp_few), ("step-free", &app.fp_step_free)] {
        save(&format!("footpaths/{name}"), file::write(release, |w| base::put_footpaths(w, paths))?)?;
    }
    let shapes = app.shapes.as_ref();
    if let Some(s) = shapes {
        s.blocks()
            .enumerate()
            .collect::<Vec<_>>()
            .par_iter()
            .try_for_each(|(i, b)| save(&format!("shapes/{i}"), file::write_one(release, b)?))?;
    }
    let near = index
        .map(|ix| {
            let queue = Mutex::new(Vec::new());
            let c = ix.near(|name, near| {
                queue.lock().unwrap().push((name.to_owned(), file::write_one(release, near)?));
                Ok(())
            })?;
            for (name, data) in queue.into_inner().unwrap() {
                save(&name, data)?;
            }
            anyhow::Ok(c)
        })
        .transpose()?;
    let text = index
        .map(|ix| ix.shards(tt, |key, shard| save(&format!("search/{key}"), file::write_one(release, shard)?)))
        .transpose()?;
    let map = base::Map {
        cells,
        lifts: walk.lifts(),
        walk_bbox: app.walk_bbox,
        walks_abroad: app.walks_abroad,
        trips,
        near,
        text,
    };
    save(
        "base",
        file::write(release, |w| {
            file::put(w, &map)?;
            base::put_timetable(w, tt)?;
            base::put_links(w, links)?;
            base::put_footpaths(w, &app.fp_normal)?;
            base::put_shapes(w, shapes.unwrap_or(&Default::default()))
        })?,
    )?;
    let total = AtomicU64::new(0);
    for (name, (n, bytes)) in sizes.into_inner().unwrap() {
        total.fetch_add(bytes, Relaxed);
        eprintln!("{name:>10}: {n:>6} files, {:>7.1} MB", bytes as f64 / 1e6);
    }
    let release = format!("{release:016x}");
    std::fs::write(out.join("release.json"), format!("{{\"format\":{},\"release\":\"{release}\",\"trips\":\"{trips:016x}\",\"feed\":{:?},\"from\":\"{}\",\"to\":\"{}\"}}\n",
        crate::FORMAT, tt.feed_version, time::fmt_date(tt.start_date), time::fmt_date(tt.end_date())))?;
    eprintln!("release {release}, {:.1} MB", total.load(Relaxed) as f64 / 1e6);
    Ok(())
}
