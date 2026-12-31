//! What every host would otherwise work out from a survey by itself.
use super::*;

/// The depth of the rails under a platform's edge.
const BED: f64 = 1.1;
/// Smaller than this (m²) a floor is no place to look at.
const LEAST: f64 = 60.;

fn id(l: &Value) -> f64 {
    crate::number(&l["id"])
}
fn z(l: &Value) -> f64 {
    crate::number(&l["z"])
}
/// The rows to change. (Indexing would add the list, as null, where there is none.)
fn rows<'a>(v: &'a mut Value, k: &str) -> impl Iterator<Item = &'a mut Value> {
    v.get_mut(k).and_then(Value::as_array_mut).into_iter().flatten()
}

/// Metres over the street by level, straight between two rows. The first and
/// the last row lie beyond every level, so there is no special case at the ends.
pub(super) fn heights(v: &mut Value) {
    let levels: Vec<_> = crate::list(&v["levels"]).iter().map(|l| (id(l), z(l))).collect();
    let end = |l: f64| [l, crate::level_height(&levels, l)];
    let mut rows = vec![end(-100.)];
    rows.extend(levels.iter().filter(|l| l.0.abs() < 100.).map(|&(l, z)| [l, z]));
    rows.push(end(100.));
    v["heights"] = json!(rows);
}

fn nearest(levels: &[Value], at: f64) -> Option<&Value> {
    levels.iter().min_by(|a, b| (z(a) - at).abs().total_cmp(&(z(b) - at).abs()))
}

/// The floor of each track: the one that has its bed at that depth, else the nearest.
pub(super) fn track_levels(v: &mut Value) {
    let levels = crate::list(&v["levels"]).to_vec();
    let cm = |z: f64| (z * 100.).round();
    let beds: Vec<_> = levels
        .iter()
        .map(|l| {
            let depth = v["trackBedDepths"][(id(l).round() as i64).to_string()].as_f64().unwrap_or(BED);
            (cm(z(l) - depth), &l["id"])
        })
        .collect();
    for t in rows(v, "tracks") {
        let at = z(t);
        let tram = t["kind"] == "tram";
        let bed = beds.iter().rev().find(|b| !tram && b.0 == cm(at)).map(|b| b.1);
        let level = bed.or_else(|| Some(&nearest(&levels, if tram { at } else { at + BED })?["id"]));
        t["level"] = level.cloned().unwrap_or_else(|| json!(0));
    }
}

fn area(ring: &Value) -> f64 {
    let ring: Vec<_> = crate::list(ring).iter().filter_map(crate::point).collect();
    let next = ring.iter().cycle().skip(1);
    ring.iter().zip(next).map(|(a, b)| a[0] * b[1] - b[0] * a[1]).sum::<f64>().abs() / 2.
}

/// The floors one can look at. With fewer than two there is nothing to choose.
pub(super) fn offered(v: &mut Value) {
    let some: Vec<_> = crate::list(&v["levels"])
        .iter()
        .map(|l| &l["id"])
        .filter(|&l| {
            let slabs = crate::list(&v["slabs"]).iter().filter(|s| s["level"].as_f64() == l.as_f64());
            slabs.map(|s| area(&s["rings"][0])).sum::<f64>() >= LEAST
        })
        .cloned()
        .collect();
    v["offered"] = json!(if some.len() > 1 { some } else { vec![] });
}

/// Plans of stations whose floors are measured though there is no model: the
/// street above the sea, and each floor over it, metres. (Zürich Flughafen:
/// docs/station3d-solid.md. Some of its lifts and stairs end on −3, which is
/// the same floor: a hand lower, so that a height still tells its level.)
fn measured(uic: &str) -> Option<(f64, &'static [(f64, f64)])> {
    (uic == "8503016")
        .then_some((430.5, &[(-3., -17.6), (-2., -17.5), (-1., -6.), (0., 0.), (0.5, 2.2), (1., 4.5), (2., 9.)]))
}

/// A plan at its true heights. The platforms its labels name are its stops, though no way leads to them.
pub(super) fn place(uic: &str, plan: &mut Value, drawing: &mut Value) -> Option<Value> {
    let (street, floors) = measured(uic)?;
    let mut known: Vec<_> = crate::list(&drawing["levels"])
        .iter()
        .filter_map(|l| Some((z(l), floors.iter().find(|f| f.0 == id(l))?.1)))
        .collect();
    known.sort_by(|a, b| a.0.total_cmp(&b.0));
    let up = |v: f64| {
        let n = known.partition_point(|k| k.0 < v);
        match (n.checked_sub(1).map(|i| known[i]), known.get(n)) {
            (Some((a, x)), Some(&(b, y))) => x + (y - x) * (v - a) / (b - a),
            (None, Some(&(a, x))) | (Some((a, x)), None) => x + v - a,
            (None, None) => v,
        }
    };
    // (the names count by the heights they were drawn at)
    let levels = crate::list(&drawing["levels"]).to_vec();
    let stops = crate::list(&drawing["labels"])
        .iter()
        .filter(|l| l["kind"] == "platform")
        .filter_map(|l| {
            Some(json!({"uic":uic,"ref":l["text"],"mode":"train","name":drawing["name"],
                "level":nearest(&levels, z(l))?["id"],"xy":[l["x"],l["y"]],"node":-1,"nodes":[]}))
        })
        .collect();
    for v in [&mut *plan, &mut *drawing] {
        v["street"] = json!(street);
        for k in ["levels", "slabs", "walls", "rooms", "labels", "tracks"] {
            for r in rows(v, k) {
                // (a track lies so far under its platforms in every plan)
                let deep = if k == "tracks" && r["kind"] != "tram" { BED } else { 0. };
                r["z"] = json!(up(z(r) + deep) - deep);
            }
        }
        for c in rows(v, "connectors") {
            for h in rows(c, "zs") {
                *h = json!(up(crate::number(h)));
            }
            for p in rows(c, "pts") {
                p[2] = json!(up(crate::number(&p[2])));
            }
        }
    }
    Some(stops)
}
