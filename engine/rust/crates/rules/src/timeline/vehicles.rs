//! Where a ride is on a trip, and the part of that trip's path it goes along.

/// Where in the stations a trip serves are all those a ride does, one right after the other. A ride has one to board at
/// and another to get off at, and each is known. Both the followed trip and the one on show ask here.
pub(crate) fn same_stops(ride: &[&String], trip: &[&String]) -> Option<usize> {
    if ride.len() < 2 || ride.iter().any(|id| id.is_empty()) {
        return None;
    }
    trip.windows(ride.len()).position(|w| w == ride)
}

/// Part of a trip, from the call `from` to the call `to` (by `seq`), and of its drawn path.
#[derive(Clone, Default)]
pub(super) struct Cut {
    pub(super) calls: Vec<u32>,
    pub(super) from: u32,
    pub(super) to: u32,
    pub(super) path_at: Vec<u32>,
    pub(super) straight_hops: Vec<u32>,
    /// How many points the path has.
    pub(super) points: usize,
    /// The calls that must be in it: one restored since the plan is only on the live trip's path.
    pub(super) stops: Vec<u32>,
}
#[derive(Debug, PartialEq)]
pub(super) struct Piece {
    pub(super) first: usize,
    pub(super) last: usize,
    pub(super) track: Option<Track>,
}
/// Points `first` to `last` of the path, with the place in them of each call.
#[derive(Debug, PartialEq)]
pub(super) struct Track {
    pub(super) first: usize,
    pub(super) last: usize,
    pub(super) path_at: Vec<usize>,
    pub(super) straight_hops: Vec<usize>,
}
impl Cut {
    pub(super) fn cut(self) -> Option<Piece> {
        let find = |seq| self.calls.iter().position(|&s| s == seq);
        let (first, last) = (find(self.from)?, find(self.to)?);
        if last <= first {
            return None;
        }
        Some(Piece { first, last, track: self.track(first, last) })
    }
    /// None without a usable path: the calls are then joined by straight lines.
    fn track(&self, first: usize, last: usize) -> Option<Track> {
        let at = self.path_at.get(first..=last).filter(|_| self.path_at.len() == self.calls.len())?;
        let at: Vec<_> = at.iter().map(|&p| p as usize).collect();
        let (lo, hi) = (at[0], at[at.len() - 1]);
        let calls = &self.calls[first..=last];
        if self.stops.iter().any(|s| !calls.contains(s)) {
            return None;
        }
        if hi <= lo || hi >= self.points || at.windows(2).any(|w| w[0] > w[1]) {
            return None;
        }
        Some(Track {
            first: lo,
            last: hi,
            path_at: at.iter().map(|p| p - lo).collect(),
            straight_hops: self
                .straight_hops
                .iter()
                .map(|&h| h as usize)
                .filter(|h| (first..last).contains(h))
                .map(|h| h - first)
                .collect(),
        })
    }
}
