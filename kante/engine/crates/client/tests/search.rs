#![cfg(not(target_arch = "wasm32"))]
//! Compare text search with the original index from the same deployment.
use anyhow::Result;
use kante_client::search::Search;
use kante_core::LatLon;
use std::{fs, path::PathBuf};

#[test]
#[ignore = "needs KANTE_BUILT and KANTE_SEARCH from the same release"]
fn search_parity() -> Result<()> {
    let dir = PathBuf::from(std::env::var("KANTE_SEARCH")?);
    let built = PathBuf::from(std::env::var("KANTE_BUILT")?);
    let ix = kante_search::load(&built.join("search.bin"))?;
    let catalog = fs::read(dir.join("index.bin"))?;
    assert!(Search::load(&catalog[..catalog.len() - 1]).is_err());
    let mut local = Search::load(&catalog)?;
    let mut lookup = |query: &str, near: Option<LatLon>| -> Result<bool> {
        for key in local.select(query) {
            let data = fs::read(dir.join(format!("{key}.bin")))?;
            local.add(key, &data)?;
        }
        let hits = local.query(query, near, None, 10)?;
        let national = ix.search(query, near, 10);
        for h in &hits {
            let source = ix.resolve(&h.id).expect("unknown result ID");
            assert_eq!(
                (&h.name, &h.detail, h.pos, h.station),
                (&source.name, &source.detail, source.pos, source.station)
            );
        }
        let same =
            !hits.is_empty() && hits.first().map(|h| &h.id) == national.first().map(|h| &h.id);
        if !same {
            eprintln!(
                "{query:?} predicted {:?}, expected {:?}",
                hits.first().map(|h| &h.name),
                national.first().map(|h| &h.name)
            );
        }
        Ok(same)
    };
    for query in [
        "Bern",
        "Zürich HB",
        "Genève",
        "Basel SBB",
        "3011",
        "Marktgasse 10 Bern",
        "Bahnhofstrasse 45 Zürich",
        "Kramgasse 49 Bern",
        "Bundeshaus",
        "Zytglogge",
        "Rue du Rhône 50 Genève",
    ] {
        assert!(lookup(query, None)?, "{query}");
    }
    let (mut names, mut addresses) = (0, 0);
    for i in 0..200 {
        let name = ix.doc_name((i * 7793 + 17) % ix.doc_count());
        names += usize::from(lookup(name, None)?);
        let id = format!("addr:{}", 2 * ((i * 49157 + 71) % ix.stats().houses));
        let h = ix.resolve(&id).unwrap();
        addresses += usize::from(lookup(&format!("{} {}", h.name, h.detail), None)?);
    }
    eprintln!("Top match on {names}/200 names and {addresses}/200 full addresses");
    assert!(names >= 180 && addresses >= 180);
    Ok(())
}
