//! Whether a day on skis or a bike is measured right now, also with the phone locked in a pocket: from coming to an area's runs, trails or lifts until
//! leaving them. For the battery less is asked for while they sit in a hut, and nothing once nothing was measured for hours.
use super::area::distance;
use super::wire::{Fix, Level, Ll};

/// Come this near a run, trail or lift, and it begins. It ends further away than it began, so that it does not go on and off (m).
const NEAR_M: f64 = 1000.;
const LEAVE_M: f64 = 2000.;
/// Within so many metres for so long, they stay (m, s).
const STILL_M: f64 = 150.;
const STILL_S: f64 = 600.;
/// Fixes rougher than this say nothing of how near they are (m): in a hut the phone may only know its mast, kilometres off.
pub(super) const VAGUE_M: f64 = 500.;
/// Only a second fix so much later (s) says that they left: one alone may be wrong by kilometres and claim to be good.
const AWAY_S: f64 = 60.;
/// At rest a fix is only looked at once they moved so far, or so long after the last one (m, s).
pub(super) const REST_M: f64 = 50.;
pub(super) const REST_S: f64 = 30.;
/// Before the first run, so far across the area or up (m), they are on their way to it.
const GOES_M: f64 = 1000.;
const CLIMBS_M: f64 = 100.;
/// So near the saved Home, they are at home (m).
pub(super) const HOME_M: f64 = 200.;
/// How long it goes on (s): after the app was opened or they got about before the first run, the same at Home, and after the last run.
const FIRST_S: f64 = 3600.;
const HOME_S: f64 = 1200.;
const LATER_S: f64 = 3. * 3600.;

#[derive(Clone, Default)]
pub(super) struct Watch {
    pub level: Level,
    /// Too long without anything measured: it has ended by itself.
    pub tired: bool,
    /// Since when they are at about the same place.
    spot: Option<(f64, Ll)>,
    /// Where they were as the time began, and the lowest height since.
    base: Option<(Ll, Option<f64>)>,
    /// The last run measured, the app opened or the way to the first run, and the latest fix (ms).
    run: Option<f64>,
    active: Option<f64>,
    latest: Option<f64>,
    from_home: bool,
    /// The first fix from elsewhere since the last one from here (ms).
    away: Option<f64>,
}

/// What a fix says of where they are.
#[derive(Default)]
pub(super) struct Seen {
    /// Near a run, trail or lift. None: not known.
    pub near: Option<bool>,
    /// Within the area itself, not only near it.
    pub inside: bool,
    pub home: bool,
    /// A stretch ended with this fix.
    pub measured: bool,
    /// What goes on goes on, but nothing begins now.
    pub may_begin: bool,
}

impl Watch {
    /// How near counts for a fix this accurate (m). None: it is too rough to tell.
    pub(super) fn reach_m(&self, acc: f64) -> Option<f64> {
        (acc <= VAGUE_M).then(|| if self.level == Level::Off { NEAR_M } else { LEAVE_M + acc })
    }
    /// How long it goes on from the latest fix if nothing more is heard (s).
    pub(super) fn left_s(&self) -> Option<f64> {
        (self.level != Level::Off).then(|| self.left())
    }
    fn left(&self) -> f64 {
        let left = |since: f64, s: f64| s - (self.latest.unwrap_or(since) - since) / 1000.;
        let first = if self.from_home { HOME_S } else { FIRST_S };
        let run = self.run.map_or(0., |t| left(t, LATER_S));
        run.max(self.active.map_or(first, |t| left(t, first))).max(0.)
    }
    /// The app is opened, or it is switched on: the time counts anew.
    pub(super) fn begin(&mut self) {
        (self.spot, self.base, self.active, self.away, self.tired) = (None, None, None, None, false);
        match self.level {
            Level::Rest => self.level = Level::Measure,
            Level::Off => (self.run, self.latest) = (None, None),
            Level::Measure => {}
        }
    }
    pub(super) fn end(&mut self) {
        (self.level, self.tired) = (Level::Off, true);
    }

    pub(super) fn step(&mut self, seen: &Seen, fix: Option<&Fix>) {
        let Some(fix) = fix else {
            if self.active.is_none() {
                self.from_home = seen.home;
            }
            if seen.near == Some(true) && self.level == Level::Off && !self.tired && seen.may_begin {
                self.level = Level::Measure;
            }
            return;
        };
        match seen.near {
            Some(false) => return self.leave(fix),
            Some(true) => self.away = None,
            None => {}
        }
        if self.level == Level::Off && (seen.near.is_none() || !seen.may_begin) {
            return;
        }
        if seen.measured {
            (self.run, self.tired) = (Some(fix.t), false);
        }
        if self.tired {
            return;
        }
        if self.active.is_none() || (self.run.is_none() && seen.inside && self.gets_about(fix)) {
            (self.active, self.base, self.from_home) = (Some(fix.t), Some((fix.ll, fix.height)), seen.home);
        }
        if let (Some(h), Some(b)) = (fix.height, &mut self.base) {
            b.1 = Some(b.1.map_or(h, |low| low.min(h)));
        }
        if seen.measured || self.spot.is_none_or(|s| distance(s.1, fix.ll) > STILL_M.max(fix.acc)) {
            self.spot = Some((fix.t, fix.ll));
        }
        self.latest = Some(fix.t);
        if self.left() <= 0. {
            return self.end();
        }
        let since = self.spot.map_or(fix.t, |s| s.0);
        self.level = if fix.t - since > STILL_S * 1000. { Level::Rest } else { Level::Measure };
    }

    fn gets_about(&self, fix: &Fix) -> bool {
        self.base.is_some_and(|(p, low)| {
            matches!((low, fix.height), (Some(low), Some(h)) if h - low >= CLIMBS_M)
                || distance(p, fix.ll) > GOES_M + fix.acc
        })
    }
    /// A fix from elsewhere.
    fn leave(&mut self, fix: &Fix) {
        if self.away.is_some_and(|t| fix.t - t >= AWAY_S * 1000.) {
            *self = Self::default();
            return;
        }
        self.away.get_or_insert(fix.t);
        if self.level != Level::Off {
            self.latest = Some(fix.t);
            if self.left() <= 0. {
                self.end();
            }
        }
    }
}
