//! Administrative boundaries with an ISO 3166 code (`ISO3166-2`, else `ISO3166-1`),
//! as open rings of `(lon, lat)` for holiday lookup (`kante_core::holidays`).

use crate::area::assemble_rings;
use crate::pbf::{for_each_node_pos, PbfSet, Section};
use anyhow::Result;
use osmpbf::RelMemberType;
use rustc_hash::FxHashMap;

#[derive(Clone, Debug, Default)]
pub struct Boundary {
    pub code: String,
    pub rings: Vec<Vec<(f64, f64)>>,
    pub loose_points: usize,
    pub missing_ways: usize,
}

fn code_of<'a>(tags: &[(&'a str, &'a str)]) -> Option<&'a str> {
    let get = |k: &str| tags.iter().find(|(tk, _)| *tk == k).map(|(_, v)| *v);
    if !matches!(get("type"), Some("boundary" | "multipolygon")) || get("boundary") != Some("administrative") { return None; }
    get("ISO3166-2").or_else(|| get("ISO3166-1")).or_else(|| get("ISO3166-1:alpha2"))
}

/// Boundaries for `wanted` codes present in `set`, in the order of `wanted`.
pub fn read_boundaries(set: &PbfSet, wanted: &[&str]) -> Result<Vec<Boundary>> {
    let rels = set.for_each_block(Section::Relations, |block| {
        let mut out = Vec::new();
        for g in block.groups() {
            for r in g.relations() {
                let tags: Vec<_> = r.tags().collect();
                let Some(code) = code_of(&tags).filter(|c| wanted.contains(c)) else { continue };
                let ways: Vec<i64> = r.members().filter(|m| m.member_type == RelMemberType::Way && matches!(m.role().unwrap_or(""), "" | "outer" | "inner")).map(|m| m.member_id).collect();
                out.push((r.id(), code.to_string(), ways));
            }
        }
        (!out.is_empty()).then_some(out)
    })?;
    let mut by_code: Vec<(String, Vec<i64>)> = Vec::new();
    let mut seen_rel: Vec<i64> = Vec::new();
    for (id, code, ways) in rels.into_iter().flatten() {
        if !seen_rel.contains(&id) && !by_code.iter().any(|(c, _)| *c == code) {
            seen_rel.push(id);
            by_code.push((code, ways));
        }
    }
    let mut way_ids: Vec<i64> = by_code.iter().flat_map(|(_, w)| w.iter().copied()).collect();
    way_ids.sort_unstable();
    way_ids.dedup();
    let mut ways: FxHashMap<i64, Vec<i64>> = FxHashMap::default();
    for (id, refs) in set.for_each_block(Section::Ways, |block| {
        let mut out = Vec::new();
        for g in block.groups() {
            for w in g.ways() {
                if way_ids.binary_search(&w.id()).is_ok() {
                    out.push((w.id(), w.refs().collect::<Vec<i64>>()));
                }
            }
        }
        (!out.is_empty()).then_some(out)
    })?.into_iter().flatten() {
        ways.entry(id).or_insert(refs);
    }
    let mut node_ids: Vec<i64> = ways.values().flatten().copied().collect();
    node_ids.sort_unstable();
    node_ids.dedup();
    let mut coords: Vec<Option<(f64, f64)>> = vec![None; node_ids.len()];
    for (i, lon, lat) in set.for_each_block(Section::Nodes, |block| {
        let mut out = Vec::new();
        for_each_node_pos(block, |id, lat, lon| {
            if let Ok(i) = node_ids.binary_search(&id) {
                out.push((i as u32, lon as f64 * 1e-7, lat as f64 * 1e-7));
            }
        });
        (!out.is_empty()).then_some(out)
    })?.into_iter().flatten() {
        coords[i as usize].get_or_insert((lon, lat));
    }
    let mut out = Vec::new();
    for code in wanted {
        let Some((_, members)) = by_code.iter().find(|(c, _)| c == code) else { continue };
        let (mut missing_ways, mut seqs) = (0, Vec::new());
        for w in members {
            match ways.get(w).and_then(|refs| refs.iter().map(|r| node_ids.binary_search(r).ok().filter(|&i| coords[i].is_some()).map(|i| i as u32)).collect::<Option<Vec<u32>>>()) {
                Some(seq) => seqs.push(seq),
                None => missing_ways += 1,
            }
        }
        let refs: Vec<&[u32]> = seqs.iter().map(Vec::as_slice).collect();
        let rings = assemble_rings(&refs);
        let in_rings: usize = rings.iter().map(Vec::len).sum();
        let all_nodes: usize = seqs.iter().map(|s| s.len().saturating_sub(1)).sum();
        out.push(Boundary { code: code.to_string(), rings: rings.into_iter().map(|r| r.into_iter().map(|i| coords[i as usize].unwrap()).collect()).collect(), loose_points: all_nodes.saturating_sub(in_rings), missing_ways });
    }
    Ok(out)
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn only_administrative_boundaries_with_a_code() {
        let t = |v: &[(&'static str, &'static str)]| code_of(v);
        assert_eq!(t(&[("type", "boundary"), ("boundary", "administrative"), ("admin_level", "4"), ("ISO3166-2", "DE-BY")]), Some("DE-BY"));
        assert_eq!(t(&[("type", "boundary"), ("boundary", "administrative"), ("admin_level", "2"), ("ISO3166-1", "LI")]), Some("LI"));
        assert_eq!(t(&[("type", "boundary"), ("boundary", "postal_code"), ("ISO3166-2", "DE-BY")]), None);
        assert_eq!(t(&[("type", "route"), ("boundary", "administrative"), ("ISO3166-2", "DE-BY")]), None);
        assert_eq!(t(&[("type", "boundary"), ("boundary", "administrative"), ("name", "Bayern")]), None);
    }
}
