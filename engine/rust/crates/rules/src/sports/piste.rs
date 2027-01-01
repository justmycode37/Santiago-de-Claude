//! The lift companies' own piste maps: a picture with places marked on it, or only a page. They are painted, not measured: the marks are kept where they are, and
//! what is between them bends along (a sum of the distances to the marks, and a flat part).
use super::area::{is_place, M_PER_DEG};
use super::wire::{Ll, PisteMap};
use serde::Deserialize;
use std::collections::BTreeMap;

/// A picture shows a place within so many metres of a mark.
const NEAR_M: f64 = 1500.;

pub(super) struct Map {
    pub shown: PisteMap,
    marks: Vec<[f64; 4]>,
    fit: Option<[Vec<f64>; 2]>,
}

fn basis(p: [f64; 2], marks: &[[f64; 4]]) -> Vec<f64> {
    let at = marks[0];
    let k = at[1].to_radians().cos();
    let (u, v) = ((p[0] - at[0]) * k, p[1] - at[1]);
    let far = marks.iter().map(|m| (u - (m[0] - at[0]) * k).hypot(v - (m[1] - at[1])));
    far.chain([1., u, v]).collect()
}

/// None: the marks lie in one line.
fn fit(marks: &[[f64; 4]]) -> Option<[Vec<f64>; 2]> {
    let n = marks.len();
    let size = n + 3;
    let mut a: Vec<Vec<f64>> = marks.iter().map(|m| [basis([m[0], m[1]], marks), vec![m[2], m[3]]].concat()).collect();
    for j in n..size {
        let row = (0..n).map(|i| a[i][j]).chain([0.; 5]).collect();
        a.push(row);
    }
    for c in 0..size {
        let r = (c..size).fold(c, |r, i| if a[i][c].abs() > a[r][c].abs() { i } else { r });
        a.swap(c, r);
        if a[c][c].abs() <= 1e-10 {
            return None;
        }
        let pivot = a[c].clone();
        for (i, row) in a.iter_mut().enumerate() {
            let f = row[c] / pivot[c];
            if i != c && f != 0. {
                row.iter_mut().zip(&pivot).skip(c).for_each(|(x, p)| *x -= f * p);
            }
        }
    }
    Some([size, size + 1].map(|col| (0..size).map(|i| a[i][col] / a[i][i]).collect()))
}

impl Map {
    fn nearest(&self, p: Ll) -> f64 {
        let k = p[1].to_radians().cos();
        self.marks.iter().map(|m| ((m[0] - p[0]) * k).hypot(m[1] - p[1]) * M_PER_DEG).fold(f64::INFINITY, f64::min)
    }
    /// Where the picture shows a place (pixels).
    pub(super) fn spot(&self, p: Ll) -> Option<Ll> {
        let size = self.shown.size?;
        if self.nearest(p) > NEAR_M {
            return None;
        }
        let b = basis(p.0, &self.marks);
        let at = self.fit.as_ref()?.each_ref().map(|w| b.iter().zip(w).map(|(b, w)| b * w).sum::<f64>());
        let inside = |v: f64, most: f64| (0.0..=most).contains(&v);
        (inside(at[0], size[0]) && inside(at[1], size[1])).then_some(Ll(at))
    }
}

pub(super) fn read(text: &str) -> Option<Vec<Map>> {
    #[derive(Deserialize)]
    #[serde(untagged)]
    enum Entry {
        One(File),
        Many(Vec<File>),
    }
    #[derive(Deserialize)]
    struct File {
        url: String,
        w: Option<f64>,
        h: Option<f64>,
        #[serde(default)]
        p: Vec<[f64; 4]>,
    }
    let all: BTreeMap<String, Entry> = serde_json::from_str(text).ok()?;
    let files = all.into_iter().flat_map(|(area, e)| {
        let list = match e {
            Entry::One(f) => vec![f],
            Entry::Many(f) => f,
        };
        list.into_iter().map(move |f| (area.clone(), f))
    });
    let sound = files.filter(|(_, f)| f.url.strip_prefix("https://").is_some_and(|r| !r.is_empty() && !r.starts_with('/')));
    let maps = sound.map(|(area, f)| {
        let marks: Vec<_> = f.p.into_iter().filter(|m| is_place(Ll([m[0], m[1]]))).collect();
        let size = match (f.w, f.h) {
            (Some(w), Some(h)) if (1.0..=30_000.).contains(&w) && (1.0..=30_000.).contains(&h) => Some(Ll([w, h])),
            _ => None,
        };
        let size = size.filter(|_| (4..=200).contains(&marks.len()));
        Map { fit: size.and_then(|_| fit(&marks)), marks, shown: PisteMap { area, url: f.url, size } }
    });
    Some(maps.collect())
}

/// The one to show at p, of the areas there, the nearest first: the first area with a picture that shows p, and of it the one with the nearest mark. Else the
/// first map of the nearest area. None where that has none: a practice lift is not on its big neighbour's painting.
pub(super) fn pick<'a>(maps: &'a [Map], areas: &[String], p: Ll) -> Option<&'a Map> {
    let first = maps.iter().find(|m| Some(&m.shown.area) == areas.first())?;
    let shows = |area: &String| {
        let there = maps.iter().filter(|m| m.shown.area == *area && m.spot(p).is_some());
        there.min_by(|a, b| a.nearest(p).total_cmp(&b.nearest(p)))
    };
    Some(areas.iter().find_map(shows).unwrap_or(first))
}
