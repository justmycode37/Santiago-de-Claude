//! Which level of a station a map shows: by itself, where the traveller is or is about to be, or by hand. It has no
//! clock and no sensors of its own, and says the same for the same news. A host keeps `state` as it is.
use super::*;

/// Stairs, an escalator, a ramp or a lift: metres along the walk, and the levels they join. (A lift goes nowhere: both
/// places are one.)
#[derive(Serialize, Deserialize, Clone, PartialEq, Debug)]
pub struct Change {
    from: f64,
    to: f64,
    start: f64,
    end: f64,
}
/// A walk by its levels: on which it starts, and where along it another one is reached.
#[derive(Serialize, Deserialize, Clone, PartialEq, Debug)]
pub struct Way {
    start: f64,
    changes: Vec<Change>,
}
impl Way {
    /// `levels`: of each point, those between two levels in shares; None: as before it, at first the street.
    fn new(line: &[Point], levels: &[Option<f64>]) -> Self {
        let start = levels.iter().flatten().next().copied().unwrap_or(0.);
        let (mut last, mut m, mut open, mut changes) = (start, 0., None::<Change>, vec![]);
        for (s, l) in line.windows(2).zip(levels.iter().skip(1)) {
            let to = m + len(sub(s[1], s[0]));
            let l = l.unwrap_or(last);
            if l == last {
                changes.extend(open.take());
            } else {
                match &mut open {
                    Some(c) if (c.end > c.start) == (l > last) => (c.to, c.end) = (to, l),
                    _ => changes.extend(open.replace(Change { from: m, to, start: last, end: l })),
                }
                // (one flight after another: a level that is one, and not a place on the stairs)
                if l == l.round() {
                    changes.extend(open.take());
                }
            }
            (last, m) = (l, to);
        }
        changes.extend(open);
        Self { start, changes }
    }
    /// The level one is on after so many of its changes.
    fn after(&self, n: usize) -> f64 {
        self.changes[..n.min(self.changes.len())].last().map_or(self.start, |c| c.end)
    }
    /// Over floors one can look at. (A journey's levels may be others: a gallery between two of them.)
    fn snapped(mut self, floors: &[f64]) -> Self {
        self.start = snapped(self.start, floors);
        for c in &mut self.changes {
            (c.start, c.end) = (snapped(c.start, floors), snapped(c.end, floors));
        }
        self
    }
}
fn snapped(l: f64, floors: &[f64]) -> f64 {
    floors.iter().copied().min_by(|a, b| (a - l).abs().total_cmp(&(b - l).abs())).unwrap_or(l)
}

/// The level so many metres along a way; on stairs that of their nearer end.
#[derive(Deserialize)]
pub(super) struct Along {
    way: Way,
    metres: f64,
}
impl Along {
    pub fn level(&self) -> f64 {
        self.way.after(self.way.changes.iter().filter(|c| self.metres >= (c.from + c.to) / 2.).count())
    }
}

/// One line of a walk, in the map's metres round the station.
#[derive(Deserialize, Clone, Debug)]
#[serde(rename_all = "camelCase")]
pub struct Part {
    pub line: Vec<[f64; 2]>,
    /// The level at each place. Our own station router has them by the model already, everybody else by the numbers of
    /// the signs.
    #[serde(default)]
    pub levels: Option<Vec<Option<f64>>>,
    /// The station whose model they are by.
    #[serde(default)]
    pub levels_of: Option<String>,
}
#[derive(Deserialize)]
pub(super) struct Walk {
    /// The station's key.
    key: String,
    /// The open station that tells the numbers of its signs from its floors; None: they are the same.
    #[serde(default)]
    station: Option<u64>,
    #[serde(default)]
    scale: Scale,
    parts: Vec<Part>,
    /// Whether each place of all the lines is in the station: on or beside one of its levels.
    inside: Vec<bool>,
}
#[derive(Serialize, Deserialize, Clone, Debug)]
pub struct Here {
    way: Way,
    /// From where to where of it is in the station, metres.
    span: [f64; 2],
    /// Its last level, if that is at this station.
    #[serde(default)]
    pub end: Option<f64>,
}
impl Walk {
    /// A walk's part in the station. None: it has none there.
    pub fn here(self) -> Result<Option<Here>, String> {
        let station = self.station.map(|id| crate::library::get(id).ok_or("unknown station")).transpose()?;
        let signs = station.and_then(|s| s.graph.signs());
        Ok(Here::new(&self.parts, &self.inside, &self.key, signs.as_ref().map(|s| (s, self.scale.0))))
    }
}
impl Here {
    /// - `inside`: whether each place of all the lines is in the station, on or beside one of its levels. `signs`: what tells
    ///   its floors from the numbers of its signs, where these differ, and the scale from the model's metres to the map's
    ///
    /// Returns: nothing where the walk has no part in the station.
    pub fn new(parts: &[Part], inside: &[bool], key: &str, signs: Option<(&kante_ways::Signs, Point)>) -> Option<Self> {
        let (mut line, mut levels) = (vec![], vec![]);
        for p in parts {
            let known = p.levels.as_ref().filter(|l| l.len() == p.line.len());
            // (another station's are of no use here)
            let known = known.filter(|_| p.levels_of.as_ref().is_none_or(|of| *of == key));
            let is_own = p.levels_of.is_some();
            levels.extend(p.line.iter().enumerate().map(|(i, at)| {
                let l = known.as_ref()?[i]?;
                match signs {
                    Some((s, scale)) if !is_own => s.floor_of(l, Some([at[0] / scale[0], at[1] / scale[1], 0.])),
                    _ => Some(l),
                }
            }));
            line.extend(&p.line);
        }
        let (mut m, mut span) = (0., None::<[f64; 2]>);
        for (i, &p) in line.iter().enumerate() {
            if i > 0 {
                m += len(sub(p, line[i - 1]));
            }
            if inside.get(i) == Some(&true) {
                span = Some([span.map_or(m, |s| s[0]), m]);
            }
        }
        let is_end = inside.len() == line.len() && inside.last() == Some(&true);
        let end = levels.last().copied().flatten().filter(|_| is_end);
        span.map(|span| Self { way: Way::new(&line, &levels), span, end })
    }
}

/// What the traveller does at the station now.
#[derive(Deserialize, Clone, Debug)]
pub struct Play {
    /// The step of the journey: another one, and what was chosen by hand is over.
    pub step: String,
    /// They are on it; else it is only looked at.
    pub followed: bool,
    #[serde(default)]
    pub walk: Option<Here>,
    /// How far along their walk they are.
    #[serde(default)]
    pub metres: f64,
    /// Without a walk: where they wait, or what is to be seen of the step.
    #[serde(default)]
    pub level: Option<f64>,
}
impl Play {
    /// They are at the station, not before it any more, nor have they left it.
    fn is_here(&self) -> bool {
        /// Metres before the station from which a walk is the station's, and after it until which it still is.
        const AHEAD: f64 = 25.;
        const AFTER: f64 = 12.;
        self.walk.as_ref().filter(|_| self.followed).is_none_or(|Here { span: [from, to], .. }| {
            self.metres > from - AHEAD && (self.metres < to + AFTER || to - from < 1.)
        })
    }
}

#[derive(Serialize, Deserialize, Default, Clone, PartialEq, Debug)]
#[serde(default)]
pub struct State {
    /// Chosen by hand; `hand` None: the station as it is seen from outside.
    by_hand: bool,
    hand: Option<f64>,
    /// Where the map would be by itself.
    own: Option<f64>,
    /// The step and its walk, and how many of the walk's changes are behind them.
    step: Option<(bool, String)>,
    way: Option<Way>,
    done: usize,
    /// What the sensors say, and since when.
    heard: Option<f64>,
    since: f64,
    /// What they were sure of last, when that was, and how many of the walk's changes were behind them then.
    known: Option<(f64, f64, usize)>,
}

#[derive(Deserialize)]
pub(super) struct Go {
    /// As the last answer had it; empty: a map that has just come to the station.
    #[serde(default)]
    state: String,
    /// The levels one can look at.
    floors: Vec<f64>,
    /// None: nothing of the journey is at this station now.
    play: Option<Play>,
    /// The level the phone's sensors are sure of.
    #[serde(default)]
    indoor: Option<f64>,
    /// It is that of their place on the station's own ways, which has waited long enough itself.
    #[serde(default)]
    matched: bool,
    /// Seconds, by a clock that only goes on.
    #[serde(default)]
    now: f64,
}
#[derive(Deserialize)]
pub(super) struct Choose {
    #[serde(default)]
    state: String,
    level: Option<f64>,
}
#[derive(Serialize)]
pub(super) struct Told {
    state: String,
    #[serde(flatten)]
    shown: Shown,
}
#[derive(Serialize, Default, Clone, Copy, PartialEq, Debug)]
#[serde(rename_all = "camelCase")]
pub struct Shown {
    /// The level to be shown; None: the station as it is seen from outside.
    pub level: Option<f64>,
    pub own: Option<f64>,
    pub by_hand: bool,
    /// The one the traveller is on. (Where a step is only looked at, nobody is there.)
    pub here: Option<f64>,
}

impl State {
    fn read(text: &str) -> Result<Self, String> {
        if text.is_empty() {
            return Ok(Self::default());
        }
        serde_json::from_str(text).map_err(|e| e.to_string())
    }
    fn told(&self, shown: Shown) -> Result<Told, String> {
        Ok(Told { state: serde_json::to_string(self).map_err(|e| e.to_string())?, shown })
    }
    fn shown(&self) -> Shown {
        let is_there = self.step.as_ref().is_some_and(|s| s.0);
        Shown {
            level: if self.by_hand { self.hand } else { self.own },
            own: self.own,
            by_hand: self.by_hand,
            here: self.own.filter(|_| is_there),
        }
    }
    /// - `floors`: the levels one can look at. `indoor`: the one the phone's sensors are sure of, and whether it is that of
    ///   their place on the station's own ways, which has waited long enough itself. `now`: seconds
    pub fn follow(&mut self, floors: &[f64], play: Option<&Play>, indoor: Option<(f64, bool)>, now: f64) -> Shown {
        let play = play.filter(|p| p.is_here()).cloned().map(|mut p| {
            p.level = p.level.map(|l| snapped(l, floors));
            p.walk = p.walk.map(|w| Here { way: w.way.snapped(floors), ..w });
            p
        });
        let is_here = play.is_some();
        self.go(play, indoor.map(|i| snapped(i.0, floors)), indoor.is_some_and(|i| i.1), now);
        let mut shown = self.shown();
        shown.here = shown.here.filter(|_| is_here);
        shown
    }
    /// The traveller has chosen a level. The one the map would show anyway: it goes by itself again.
    pub fn choose(&mut self, level: Option<f64>) -> Shown {
        (self.by_hand, self.hand) = if level == self.own { (false, None) } else { (true, level) };
        self.shown()
    }

    fn go(&mut self, play: Option<Play>, indoor: Option<f64>, matched: bool, now: f64) {
        // (what was chosen by hand holds: nothing new has begun)
        let Some(play) = play else {
            (self.own, self.heard, self.known) = (None, None, None);
            return;
        };
        let step = Some((play.followed, play.step));
        if step != self.step {
            *self = Self { step, way: self.way.take(), ..Self::default() };
        }
        let way = play.walk.map(|w| w.way);
        // (a new walk at the same step, from where they are: what was behind them on the old one is not on this one)
        let is_new = way != self.way;
        if is_new {
            (self.way, self.done) = (way, 0);
        }
        self.own = match &self.way {
            Some(way) if play.followed => {
                self.done = follow(way, self.done, play.metres);
                Some(way.after(self.done))
            }
            Some(way) => play.level.or(Some(way.after(usize::MAX))),
            None => play.level,
        };
        if let Some(k) = self.known.as_mut().filter(|_| is_new) {
            k.2 = self.done;
        }
        if self.way.is_some() && !play.followed {
            (self.heard, self.known) = (None, None);
        } else {
            self.listen(indoor, matched, now);
        }
    }

    /// The sensors know better, once they have said it for a while. On stairs and between two levels they are sure of
    /// nothing for some seconds: then what they were sure of last holds, until the walk itself comes to another level.
    fn listen(&mut self, indoor: Option<f64>, matched: bool, now: f64) {
        /// So long the sensors have to say another level than the walk does, and so long it holds after they said it
        /// last, seconds.
        const SURE: f64 = 2.;
        const KEEPS: f64 = 20.;
        if let Some(l) = indoor.filter(|_| matched) {
            (self.heard, self.since, self.known, self.own) = (indoor, now, Some((l, now, self.done)), indoor);
            return;
        }
        if self.heard != indoor {
            (self.heard, self.since) = (indoor, now);
        }
        if let Some(l) = indoor.filter(|_| indoor == self.own || now - self.since >= SURE) {
            self.known = Some((l, now, self.done));
        }
        self.known = self.known.filter(|k| k.2 == self.done && now - k.1 <= KEEPS);
        self.own = self.known.map(|k| k.0).or(self.own);
    }
}
/// How many changes of a walk are behind them now.
fn follow(way: &Way, done: usize, m: f64) -> usize {
    /// So much of a flight is behind one when the map goes to its other end; so many metres before it one has to be
    /// again until it goes back.
    const SHARE: f64 = 0.3;
    const BACK: f64 = 6.;
    let c = &way.changes;
    let mut done = done.min(c.len());
    // (a lift is one place, and a fix just short of it is at it)
    let is_behind = |c: &Change| m >= c.from + (c.to - c.from) * SHARE - if c.to > c.from { 0. } else { 1. };
    while c.get(done).is_some_and(is_behind) {
        done += 1;
    }
    while done > 0 && m < c[done - 1].from - BACK {
        done -= 1;
    }
    done
}
impl Go {
    pub fn shown(self) -> Result<Told, String> {
        let mut state = State::read(&self.state)?;
        let indoor = self.indoor.map(|l| (l, self.matched));
        let shown = state.follow(&self.floors, self.play.as_ref(), indoor, self.now);
        state.told(shown)
    }
}
impl Choose {
    pub fn shown(self) -> Result<Told, String> {
        let mut state = State::read(&self.state)?;
        let shown = state.choose(self.level);
        state.told(shown)
    }
}
