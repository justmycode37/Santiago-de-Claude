//! The hill a bridge's way comes to behind its end: where a tunnel takes it in, and what of the land it goes up. For how the plain
//! bridges end (`ends`) and the landmarks' (`model_ends`): both ask with the way's own middle, `place`, so many metres behind the
//! end, or before it.
use super::ends::TELLING;
use super::file::{Way, Ways};
use super::mesh::Maker;
use glam::DVec2;

impl Maker<'_> {
    /// Metres behind the end at which a tunnel's front takes the way in, on land of any level: the tunnels' own file knows it. Below
    /// zero: it does so before the end already, and the way is not out again by then. None: none does.
    /// - `kind`: a track goes into no road's tube beside its own, nor a road into a track's. None, or a tram, which has a tube of either
    ///   kind: any
    /// - `z`: how high the way is, above the sea; `far`: metres behind the end up to which it matters
    pub fn tunnel_mouth(&self, kind: Option<Way>, z: f64, far: f64, place: &dyn Fn(f64) -> DVec2) -> Option<f64> {
        let (tunnels, frame) = (self.base.tunnels?, &self.base.frame);
        let at = frame.mercator(place(0.));
        let (mut last, mut next): (Option<(f64, bool)>, Option<f64>) = (None, None);
        let rail = kind.filter(|k| *k != Way::Tram).map(|k| Ways::RAILS.has(k));
        for front in tunnels.fronts(at, 45.) {
            let (middle, inward) = (frame.metres(front.place()), front.inward());
            for hole in
                tunnels.file.holes[front.holes.clone()].iter().filter(|h| rail.is_none_or(|r| r == h.way.is_rail()))
            {
                let floor = tunnels.file.points[hole.line.start];
                let tip = middle + floor.truncate();
                // (not one on another storey)
                if (front.sea + floor.z - z).abs() >= 3. {
                    continue;
                }
                // (the way may come to it askew, and in a bend)
                let (mut s, mut go) = (0., 0.);
                for _ in 0..3 {
                    go = (place(s + 0.5) - place(s - 0.5)).dot(inward);
                    if go.abs() <= 0.5 {
                        break;
                    }
                    s = (s + (tip - place(s)).dot(inward) / go).clamp(-30., 30.);
                }
                if go.abs() <= 0.5 || place(s).distance(tip) >= hole.wide / 2. {
                    continue;
                }
                if s <= 0. && s > last.map_or(-25., |l| l.0) {
                    last = Some((s, go > 0.));
                } else if s > 0. && s < far && go > 0. {
                    next = Some(next.map_or(s, |n| n.min(s)));
                }
            }
        }
        last.filter(|l| l.1).map(|l| l.0).or(next)
    }

    /// Whether the way ends so many metres behind the end because of the land: that is higher than the deck there, and no bank, or too
    /// coarse to tell. A bank is less steep than 1.2 m in a metre, over any 3 m between the row before and here.
    /// - `before`: metres behind the end of the row before
    pub fn is_stopped(&self, s: f64, before: f64, z: f64, place: &dyn Fn(f64) -> DVec2) -> bool {
        const STEP: f64 = 1.4;
        if self.base.ground(place(s)).is_none_or(|land| land <= z + 1. + s * 0.15) {
            return false;
        }
        if s <= 0. || self.base.rough >= TELLING {
            return true;
        }
        let mut at = s;
        loop {
            let [low, high] = [at - STEP, at + STEP].map(|s| self.base.ground(place(s)));
            if low.zip(high).is_none_or(|(low, high)| high - low >= 1.2 * 2. * STEP) {
                return true;
            }
            at -= STEP;
            if at <= before {
                return false;
            }
        }
    }
}
