#![cfg(not(target_arch = "wasm32"))]
//! Real data check against the national walking graph, independent of tile boundaries.
use anyhow::{Context, Result};
use kante_client::tiles::{export, Builder, Catalog};
use kante_core::*;
use kante_walk::{SnapOptions, WalkIndex, WalkRouter, WALKINDEX_SCHEMA};
use std::{fs, path::PathBuf, sync::Arc};

#[test]
#[ignore = "needs KANTE_BUILT and KANTE_WALK from the same release"]
fn walking_parity() -> Result<()> {
    let dir = PathBuf::from(std::env::var("KANTE_BUILT")?);
    let tiles = PathBuf::from(std::env::var("KANTE_WALK")?);
    let catalog = Catalog::load(&fs::read(tiles.join("index.bin"))?)?;
    let (g, links, tt) = export::source(&dir)?;
    let graph = Arc::new(g);
    let mut full = if dir.join("walkindex.bin").exists() {
        let ix: WalkIndex = io::load(&dir.join("walkindex.bin"), WALKINDEX_SCHEMA)?;
        WalkRouter::with_index(graph, ix).context("stale walk index")?
    } else {
        WalkRouter::new(graph)
    };
    let linked: Vec<_> = links
        .links
        .iter()
        .enumerate()
        .filter(|(_, l)| l.matched != LinkMatch::None)
        .collect();
    full.set_stops(&linked.iter().map(|(_, l)| l.snap_edge).collect::<Vec<_>>());
    let at = time::parse_iso("2026-12-28T08:00").unwrap();
    let mut checked = 0;
    for (lat, lon) in [
        (46.948, 7.4474),
        (47.371, 8.539),
        (47.556, 7.588),
        (46.2044, 6.1432),
        (46.0207, 7.7491),
        (46.9487, 7.4402),
        (46.5197, 6.6323),
        (46.0037, 8.9511),
    ] {
        let p = LatLon::from_deg(lat, lon);
        let mut builder = Builder::default();
        for key in catalog.keys(p)? {
            let bytes = fs::read(tiles.join(format!("{key}.bin")))?;
            assert!(builder.add(&catalog, "wrong", &bytes).is_err());
            assert!(builder
                .add(&catalog, &key, &bytes[..bytes.len() - 1])
                .is_err());
            builder.add(&catalog, &key, &bytes)?;
        }
        let local = builder.build()?;
        let end = local.end(p, at)?;
        let targets: Vec<_> = linked
            .iter()
            .filter(|(_, l)| l.snap_pos.dist_m(&p) < 1500.)
            .collect();
        let snaps: Vec<_> = targets.iter().map(|(_, l)| l.snap()).collect();
        for backwards in [false, true] {
            let mut profile = WalkProfile::normal(DEFAULT_SPEED_MPS);
            profile.at = Some(WalkTime::from_unix(at));
            let start = full
                .snap_mainland(
                    p,
                    &SnapOptions {
                        profile: Some(profile),
                        ..Default::default()
                    },
                    1,
                )
                .pop()
                .context("missing snap")?;
            profile.backwards = backwards;
            let costs = full.many_to_many(&[(start, start.dist_m, 0.)], &snaps, &profile, 870.);
            let expected: Vec<_> = targets
                .iter()
                .zip(costs)
                .filter_map(|((i, _), c)| {
                    let s = c?.secs(DEFAULT_SPEED_MPS).ceil() as i32 + 30;
                    (s <= 900).then_some((*i as u32, s))
                })
                .collect();
            let got = end.reach(&tt, backwards)?;
            assert!(!expected.is_empty(), "no reachable stops at {p:?}");
            assert_eq!(expected, got, "reach from {p:?}, backwards={backwards}");
            checked += got.len();
            for &(s, _) in got.iter().step_by(7) {
                let target = links.links[s as usize].snap();
                let (a, b) = if backwards {
                    (target, start)
                } else {
                    (start, target)
                };
                profile.backwards = false;
                let path = full.route(&a, &b, &profile).context("no path")?;
                let tiled = end.path(s, backwards)?;
                assert_eq!(path.geometry, tiled.geometry);
                assert_eq!(path.levels, tiled.levels);
                assert_eq!(path.cost, tiled.cost);
            }
        }
    }
    eprintln!("Matched {checked} directional walking times");
    Ok(())
}
