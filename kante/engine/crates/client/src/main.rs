//! Export from a single Kante release, or run a reference query on the exported snapshot.
use anyhow::{bail, ensure, Result};
use kante_client::{pack, Planner};
use kante_core::{io, time, LinkData, Timetable, LINKS_SCHEMA, TIMETABLE_SCHEMA};
use std::{fs, path::Path};

fn main() -> Result<()> {
    let args: Vec<_> = std::env::args().skip(1).collect();
    match &args[..] {
        #[cfg(not(target_arch = "wasm32"))]
        [cmd, built, out] if cmd == "near" => kante_client::search::spatial(Path::new(built), Path::new(out))?,
        #[cfg(not(target_arch = "wasm32"))]
        [cmd, built, out] if cmd == "search" => kante_client::search::export(Path::new(built), Path::new(out))?,
        #[cfg(not(target_arch = "wasm32"))]
        [cmd, built, out] if cmd == "walk" => kante_client::tiles::export::pack(Path::new(built), Path::new(out))?,
        [cmd, built, out] if cmd == "pack" => {
            let dir = Path::new(built);
            let tt: Timetable = io::load(&dir.join("timetable.bin"), TIMETABLE_SCHEMA)?;
            let links: LinkData = io::load(&dir.join("links.bin"), LINKS_SCHEMA)?;
            ensure!(links.timetable == tt.stops_fingerprint(), "links and timetable do not match");
            eprintln!(
                "{} stations, {} trips, {} to {}",
                tt.stations.len(),
                tt.trips.len(),
                time::fmt_date(tt.start_date),
                time::fmt_date(tt.end_date())
            );
            let tmp = Path::new(out).with_extension("tmp");
            pack(fs::File::create(&tmp)?, &tt, &links.normal)?;
            fs::rename(tmp, out)?;
            for (name, paths) in [("step-free.bin", &links.step_free), ("few.bin", &links.few)] {
                let file = Path::new(out).with_file_name(name);
                kante_client::pack_paths(fs::File::create(file)?, &tt.feed_version, paths)?;
            }
            fs::write(Path::new(out).with_file_name("meta.json"),serde_json::to_vec(&serde_json::json!({
                "feed":tt.feed_version,"validFrom":time::fmt_date(tt.start_date),"validTo":time::fmt_date(tt.end_date())
            }))?)?;
        }
        [cmd, file, from, to, at] if cmd == "plan" => {
            let planner = Planner::load(fs::read(file)?)?;
            println!("{}", planner.plan(from, to, at)?);
        }
        _ => bail!("expected pack BUILT OUT, walk BUILT DIR, search BUILT DIR or plan SNAPSHOT FROM TO DEPARTURE"),
    }
    Ok(())
}
