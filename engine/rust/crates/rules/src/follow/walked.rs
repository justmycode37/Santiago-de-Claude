//! What of a walk is behind them, as it is drawn once they go another way.
use super::wire::WalkedPiece;
use super::Line;
use crate::geo::{between, dist_km, dist_m, off_segment, Place};

/// So near (m) they are at a place again, and a way round is longer than this (m).
const NEAR_M: f64 = 2.5;
const ROUND_M: f64 = 18.;

impl Line {
    pub(super) fn first_ahead(&self) -> Option<Place> {
        self.points.get(self.walked).map(place)
    }
}
impl WalkedPiece {
    pub(super) fn km(&self) -> f64 {
        self.points.windows(2).map(|w| dist_km(w[0], w[1])).sum()
    }
    fn level(&self, k: usize) -> f64 {
        self.levels.get(k).copied().unwrap_or_default()
    }
}
fn place(p: &[f64; 3]) -> Place {
    Place { lat: p[0], lon: p[1] }
}

/// The line up to so many km, in its mapped and its guessed pieces.
pub(super) fn behind(line: &Line, km: f64) -> Vec<WalkedPiece> {
    let mut out: Vec<WalkedPiece> = Vec::new();
    for (k, w) in line.points.windows(2).enumerate() {
        let (a, b) = (w[0][2], w[1][2]);
        if a >= km {
            break;
        }
        let mid = (a + b.min(km)) / 2.;
        let guess = line.guesses.iter().any(|&[from, to]| (from..=to).contains(&mid));
        // (the end of the walked part and the start of the rest are two pieces)
        if out.last().is_none_or(|p| p.guess != guess) || k + 1 == line.walked {
            let levels = line.levels.get(k).map(|z| z.unwrap_or_default()).into_iter().collect();
            out.push(WalkedPiece { points: vec![place(&w[0])], levels, guess });
        }
        let piece = out.last_mut().unwrap();
        let is_whole = b <= km;
        piece.points.push(if is_whole {
            place(&w[1])
        } else {
            between(place(&w[0]), place(&w[1]), (km - a) / (b - a))
        });
        if let Some(z) = line.levels.get(k + usize::from(is_whole)) {
            piece.levels.push(z.unwrap_or_default());
        }
    }
    out
}

/// Straight on from `a` to `b`, where nobody saw them walk.
pub(super) fn go_on(all: &mut Vec<WalkedPiece>, a: Place, b: Place, level: Option<f64>) {
    if dist_km(a, b) > 0.001 {
        let was = all.last().and_then(|p| p.levels.last().copied());
        let levels = was.zip(level).map(|(a, b)| vec![a, b]).unwrap_or_default();
        all.push(WalkedPiece { points: vec![a, b], levels, guess: true });
    }
}

/// Who comes past a place again has gone round: what is drawn behind them is one line from there on, without the loop.
/// The same place is on the same floor, and a corner they came round just now is none.
pub(super) fn without_loops(mut all: Vec<WalkedPiece>) -> Vec<WalkedPiece> {
    let Some((end, top)) = all.last().and_then(|p| Some((*p.points.last()?, p.level(p.points.len() - 1)))) else {
        return all;
    };
    let whole = all.iter().map(WalkedPiece::km).sum::<f64>() * 1000.;
    let mut gone = 0.;
    for k in 0..all.len() {
        let p = &all[k];
        for i in 1..p.points.len() {
            let (a, b) = (p.points[i - 1], p.points[i]);
            let len = dist_m(a, b);
            let (d, t) = off_segment(end, a, b).map_or((dist_m(end, a), 0.), |q| (q.d, q.t));
            let is_level = [i - 1, i].iter().all(|&j| (p.level(j) - top).abs() < 0.6);
            if d < NEAR_M && whole - gone - t * len > ROUND_M && is_level {
                let at = between(a, b, t);
                all.truncate(k + 1);
                let p = &mut all[k];
                let is_known = p.levels.len() == p.points.len();
                p.points.truncate(i);
                p.points.extend([at, end]);
                p.levels.truncate(i);
                if is_known {
                    p.levels.extend([top, top]);
                }
                return all;
            }
            gone += len;
        }
    }
    all
}
