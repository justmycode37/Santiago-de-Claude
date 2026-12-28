//! A vehicle's own pictures. Cache each comparison until the departure board changes.
use crate::display::{compare, Board, Observation, Reading, Shows};
use crate::Area;

const SAME: f64 = 0.12;
const SUPPORT: f64 = 6.0;
const HOLD: f64 = 8.0;
const MEMORY: f64 = 20.0;
const MAX_PICTURES: usize = 6;

#[derive(Clone)]
struct Picture {
    at: f64,
    seen: Observation,
    width: f64,
    two: bool,
    said: Reading,
}

fn two_displays(seen: &Observation, width: f64, board: &Board) -> bool {
    let mut words: Vec<_> = seen
        .texts
        .iter()
        .filter(|t| t.text.split(|c: char| !c.is_alphabetic()).any(|s| s.chars().count() >= 3))
        .collect();
    if words.len() < 2 {
        return false;
    }
    words.sort_by(|a, b| a.at.x.total_cmp(&b.at.x));
    let mut found = false;
    while !words.is_empty() {
        let left = words[0].at.x;
        let mut right = words[0].at.right();
        let n = words
            .iter()
            .take_while(|w| {
                if w.at.x - right > width * 0.12 {
                    return false;
                }
                right = right.max(w.at.right());
                true
            })
            .count();
        if !found && n == words.len() {
            return false;
        }
        let mut texts: Vec<_> = words.drain(..n).cloned().collect();
        for t in &seen.texts {
            if t.at.x >= left - width * 0.1
                && t.at.right() <= right + width * 0.1
                && t.text.contains(|c: char| c.is_ascii_digit())
                && !texts.contains(t)
            {
                texts.push(t.clone());
            }
        }
        if matches!(
            compare(&Observation { texts, quality: seen.quality }, board).shows,
            Shows::One(_) | Shows::EndsBefore(_) | Shows::NotWanted(_)
        ) {
            if found {
                return true;
            }
            found = true;
        }
    }
    false
}

impl Picture {
    fn judge(&mut self, board: &Board) {
        self.two |= two_displays(&self.seen, self.width, board);
        self.said = compare(&self.seen, board);
    }
    fn names(&self) -> bool {
        !self.two
            && matches!(
                self.said.shows,
                Shows::One(_) | Shows::NotWanted(_) | Shows::OutOfService | Shows::EndsBefore(_)
            )
    }
    fn clear(&self) -> bool {
        self.names() && (self.said.sure >= 0.35 || self.said.shows == Shows::OutOfService)
    }
}

fn same(a: &Shows, b: &Shows) -> bool {
    match (a, b) {
        (Shows::One(x), Shows::One(y)) => x.departures == y.departures,
        _ => a == b,
    }
}
fn agrees(a: &Shows, b: &Shows) -> bool {
    match (a, b) {
        (Shows::One(x), Shows::NotWanted(ys)) | (Shows::NotWanted(ys), Shows::One(x)) => ys.contains(&x.departures),
        (Shows::NotWanted(xs), Shows::NotWanted(ys)) => xs.iter().any(|x| ys.contains(x)),
        _ => same(a, b),
    }
}
fn mine(s: &Shows) -> bool {
    matches!(s, Shows::One(one) if one.wanted)
}

fn recent(pics: &[Picture]) -> &[Picture] {
    let latest = pics.last().unwrap().at;
    &pics[pics.partition_point(|p| latest - p.at > 2.0)..]
}

struct Memory {
    said: Reading,
    last: f64,
    support: Vec<Picture>,
    against: Option<f64>,
}

pub(crate) struct Answer<'a> {
    pub reading: Option<&'a Reading>,
    pub frames: usize,
    pub until: f64,
    pub reason: &'static str,
}

/// Already associated pictures (the labelled display benchmark), without detector or memory effects.
pub(crate) fn consensus(
    board: &Board,
    now: f64,
    seen: impl Iterator<Item = (f64, Observation)>,
) -> Option<(Reading, usize)> {
    let mut pics: Vec<_> = seen
        .filter(|(at, _)| (0.0..=2.0).contains(&(now - at)))
        .map(|(at, seen)| Picture { at, said: compare(&seen, board), seen, width: 0.0, two: false })
        .collect();
    pics.sort_by(|a, b| a.at.total_cmp(&b.at));
    pics.dedup_by(|a, b| a.at == b.at);
    if now - pics.last()?.at >= 0.8 {
        return None;
    }
    decide(&pics, board.alone).ok().map(|(r, n)| (r.clone(), n))
}

/// What the strongest three pictures say, checked against *all* the rival pictures.
fn decide(pics: &[Picture], alone: bool) -> Result<(&Reading, usize), &'static str> {
    let mut votes: Vec<_> = pics.iter().filter(|p| p.names()).collect();
    let closed = votes.iter().filter(|p| p.said.shows == Shows::OutOfService).count();
    if closed > 0 {
        return Ok((&votes.iter().find(|p| p.said.shows == Shows::OutOfService).unwrap().said, closed));
    }
    if pics.iter().any(|p| p.two) {
        return Err("ambiguous_display");
    }
    votes.sort_by(|a, b| b.said.sure.total_cmp(&a.said.sure));
    let best = *votes.first().ok_or("display_unreadable")?;
    let top = &votes[..votes.len().min(3)];
    let count = |p: &Picture| top.iter().filter(|q| same(&p.said.shows, &q.said.shows)).count();
    let leader = top
        .iter()
        .copied()
        .find(|p| count(p) >= 2 && top.iter().all(|q| !same(&p.said.shows, &q.said.shows) || q.said.sure >= 0.35));
    let (winner, ratio) = if let Some(p) = leader {
        (p, 0.8)
    } else if best.said.sure >= 0.6 {
        (best, 0.5)
    } else {
        return Err("insufficient_temporal_evidence");
    };
    let backs = |p: &Picture| p.names() && same(&p.said.shows, &winner.said.shows);
    if votes.iter().any(|p| !backs(p) && p.said.sure >= winner.said.sure * ratio) {
        return Err("display_matches_several_departures");
    }
    let n = votes.iter().filter(|p| backs(p)).count();
    if alone && mine(&winner.said.shows) {
        let latest = pics.last().unwrap();
        if n < 3 || !backs(latest) || latest.at - pics.iter().find(|p| backs(p)).unwrap().at < 0.8 {
            return Err("insufficient_temporal_evidence");
        }
    }
    Ok((&winner.said, n))
}

#[derive(Default)]
pub(crate) struct Evidence {
    pics: Vec<Picture>,
    memory: Option<Memory>,
    two: Option<f64>,
    expired: bool,
}

impl Evidence {
    pub fn known(&self) -> bool {
        self.memory.as_ref().is_some_and(|m| m.against.is_none())
    }
    pub fn expire(&mut self, at: f64) {
        if self.memory.as_ref().is_some_and(|m| at - m.last > MEMORY) {
            self.memory = None;
        }
        if self.pics.last().is_some_and(|p| at - p.at > HOLD) {
            self.pics.clear();
            self.expired = true;
        }
    }
    pub fn doubt(&mut self, at: f64) -> bool {
        if let Some(m) = &mut self.memory {
            m.against.replace(at).is_some()
        } else {
            !self.pics.is_empty()
        }
    }
    pub fn answer(&self, alone: bool) -> Answer<'_> {
        let mut out =
            Answer { reading: None, frames: 0, until: 0.0, reason: if self.expired { "expired" } else { "no_read" } };
        if let Some(m) = &self.memory {
            out.until = m.last + MEMORY;
            if m.against.is_some() {
                out.reason = "display_contradicted";
            } else {
                out.reading = Some(&m.said);
                out.frames = m.support.len();
            }
        } else if let Some(last) = self.pics.last() {
            out.until = last.at + HOLD;
            match decide(recent(&self.pics), alone) {
                Ok((said, n)) => {
                    out.reading = Some(said);
                    out.frames = n;
                }
                Err(reason) => out.reason = reason,
            }
        }
        out
    }
    pub fn raw(&self) -> Option<(f64, String)> {
        let p = self.pics.last()?;
        if p.two || self.memory.is_some() {
            return None;
        }
        let mut words: Vec<_> = p.seen.texts.iter().filter(|t| t.score >= 0.8).collect();
        words.sort_by(|a, b| a.at.x.total_cmp(&b.at.x));
        let raw = words.iter().map(|t| t.text.as_str()).collect::<Vec<_>>().join(" ");
        Some((p.at + 0.9, raw.chars().take(64).collect()))
    }
    // Return true when the identity must be discarded.
    pub fn record(&mut self, board: &Board, seen: Observation, area: Area, at: f64, now: f64, remember: bool) -> bool {
        self.expire(now);
        if self.pics.last().is_some_and(|p| p.at - at > 2.0) {
            return false;
        }
        self.expired = false;
        let i = if let Some(i) = self.pics.iter().position(|p| (p.at - at).abs() <= SAME) {
            let old = &mut self.pics[i];
            old.seen.quality = old.seen.quality.max(seen.quality);
            for t in seen.texts {
                if old.seen.texts.len() < 24
                    && !old.seen.texts.iter().any(|o| o.text == t.text && o.at.alike(&t.at) > 0.5)
                {
                    old.seen.texts.push(t);
                }
            }
            old.judge(board);
            i
        } else {
            let i = self.pics.partition_point(|p| p.at < at);
            let two = two_displays(&seen, area.w, board);
            self.pics.insert(i, Picture { at, said: compare(&seen, board), seen, width: area.w, two });
            i
        };
        let latest = self.pics.last().unwrap().at;
        let drop = self.pics.partition_point(|p| latest - p.at > SUPPORT);
        self.pics.drain(..drop);
        let fresh = &self.pics[i - drop];
        let at = fresh.at;
        if fresh.two {
            self.two = Some(self.two.unwrap_or(at).max(at));
        }
        if let Some(m) = &mut self.memory {
            if fresh.clear() && agrees(&fresh.said.shows, &m.said.shows) {
                m.last = m.last.max(at);
                m.against = m.against.filter(|t| *t > at);
                if !m.support.iter().any(|p| (p.at - at).abs() <= SAME) {
                    let i = m.support.partition_point(|p| p.at < at);
                    m.support.insert(i, fresh.clone());
                    if m.support.len() > MAX_PICTURES {
                        m.support.remove(0);
                    }
                }
            } else if fresh.clear()
                || fresh.two
                || (fresh.said.shows == Shows::Unlisted && m.said.shows != Shows::OutOfService)
            {
                if m.against.is_some_and(|t| (t - at).abs() > SAME) {
                    return true;
                }
                m.against = Some(at);
            }
            return false;
        }
        // A number and destination that don't leave here also take back a weak identification.
        if fresh.said.shows == Shows::Unlisted && self.pics.iter().any(|p| mine(&p.said.shows) && p.at <= at) {
            return true;
        }
        if !remember || self.two.is_some_and(|t| latest - t <= SUPPORT) {
            return false;
        }
        let mut support: Vec<_> = self.pics.iter().filter(|p| p.clear()).collect();
        if support.is_empty()
            || support
                .iter()
                .enumerate()
                .any(|(i, p)| support[..i].iter().any(|q| !agrees(&p.said.shows, &q.said.shows)))
        {
            return false;
        }
        let window = recent(&self.pics);
        let enough = decide(window, board.alone).ok().filter(|(_, n)| *n >= 2).map(|(r, _)| r);
        let own = mine(&fresh.said.shows);
        let repeated = if own && board.alone {
            support.len() >= 3 && support.last().unwrap().at - support[0].at >= 0.8
        } else {
            support.len() >= 2 || (own && fresh.said.sure >= 0.8)
        };
        if let Some(said) = enough.or_else(|| (fresh.clear() && repeated).then_some(&fresh.said)) {
            // A weak picture can back a winning two-second vote, but cannot establish memory
            // on its own. Keep the actual picture so a new board can check it again.
            if enough.is_some() && support.len() < MAX_PICTURES {
                let weak = window.iter().rev().filter(|p| !p.clear() && p.names() && same(&p.said.shows, &said.shows));
                support.extend(weak.take(MAX_PICTURES - support.len()));
                support.sort_by(|a, b| a.at.total_cmp(&b.at));
            }
            let from = support.len().saturating_sub(MAX_PICTURES);
            self.memory = Some(Memory {
                said: said.clone(),
                last: support.last().unwrap().at,
                against: None,
                support: support.into_iter().skip(from).cloned().collect(),
            });
        }
        false
    }

    pub fn refresh(&mut self, board: &Board, old: &[Option<String>], new: &[Option<String>], at: f64) -> bool {
        self.expire(at);
        if self.memory.is_none() && self.pics.is_empty() {
            return true;
        }
        for p in &mut self.pics {
            p.judge(board);
        }
        let Some(m) = &mut self.memory else {
            return true;
        };
        // Indices change when a departure is removed or the board is reordered.
        let keys = |s: &Shows, names: &[Option<String>]| -> Vec<String> {
            let key = |d: &Vec<usize>| names[d[0]].clone().unwrap_or_default();
            match s {
                Shows::One(x) => vec![key(&x.departures)],
                Shows::NotWanted(xs) => xs.iter().map(key).collect(),
                Shows::OutOfService => vec!["closed".into()],
                Shows::EndsBefore(i) => vec![format!("end:{i}")],
                _ => vec![],
            }
        };
        let was = keys(&m.said.shows, old);
        for p in &mut m.support {
            p.judge(board);
            if p.two || p.said.shows == Shows::Unlisted {
                return false;
            }
            if p.names() && !keys(&p.said.shows, new).iter().any(|k| was.contains(k)) {
                return false;
            }
        }
        if let Ok((said, 2..)) = decide(recent(&m.support), board.alone) {
            m.said = said.clone();
            m.support.retain(|p| p.clear() || (p.names() && same(&p.said.shows, &m.said.shows)));
            return true;
        }
        m.support.retain(Picture::clear);
        let ok = &m.support;
        if ok.len() < 2 && !ok.iter().any(|p| mine(&p.said.shows) && p.said.sure >= 0.8) {
            return false;
        }
        if board.alone && mine(&ok[0].said.shows) && (ok.len() < 3 || ok.last().unwrap().at - ok[0].at < 0.8) {
            return false;
        }
        m.said = ok.last().unwrap().said.clone();
        true
    }
}
