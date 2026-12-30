use serde::{Deserialize, Serialize};
use serde_json::{json, Value};

#[derive(Clone, Copy, Default, Deserialize, Serialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
enum Page {
    #[default]
    Now,
    Map,
    Explore,
}

const PAGES: [Page; 3] = [Page::Now, Page::Map, Page::Explore];

#[derive(Clone, Copy, Default, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
enum Screen {
    #[default]
    Other,
    Options, Saved, Language, Privacy, Addons, Fares, Ar,
    Results,
    Details,
    Follow,
    Board,
    Service,
    Search,
    Start,
    Place,
    Settings,
    Onboarding,
    Explore,
    Community,
    Addon,
    Outing,
    Time,
    Station,
    MapOnly,
    Nearby,
    Onboard,
    Now,
    Stations,
}
use Screen::*;

impl Screen {
    fn is_trip(self) -> bool {
        matches!(self, Results | Details)
    }
    fn needs_map(self) -> bool {
        matches!(self, Follow | MapOnly)
    }
    fn over_map(self) -> bool {
        matches!(self, Time | Station | Ar)
    }
    fn needs_colours(self) -> bool {
        matches!(self, Results | Details | Board | Service | Nearby | Now | Onboard | Follow)
    }
}

#[derive(Clone, Copy, Serialize, Deserialize)]
struct Card {
    id: usize,
    #[serde(default)]
    kind: Screen,
}
#[derive(Deserialize, Serialize, Default)]
#[serde(default)]
struct State {
    page: Page,
    stacks: [Vec<Card>; 3],
    origin: Option<Page>,
}
impl State {
    fn stack(&self) -> &[Card] {
        &self.stacks[self.page as usize]
    }
    fn stack_mut(&mut self) -> &mut Vec<Card> {
        &mut self.stacks[self.page as usize]
    }
    fn top(&self) -> Option<Screen> {
        self.stack().last().map(|c| c.kind)
    }
    fn trip_at(&self, page: Page) -> bool {
        self.stacks[page as usize].iter().any(|c| c.kind.is_trip())
    }
    fn claim(&mut self, page: Page) {
        for other in PAGES {
            if other != page {
                self.stacks[other as usize].retain(|c| !c.kind.is_trip());
            }
        }
    }
}

#[derive(Deserialize)]
#[serde(tag = "type", rename_all = "camelCase", rename_all_fields = "camelCase")]
enum Event {
    Open {
        card: Card,
        #[serde(default)]
        duplicate: bool,
    },
    Back {
        #[serde(default)]
        pin: bool,
        #[serde(default)]
        waiting: bool,
        #[serde(default)]
        preview: bool,
        #[serde(default)]
        choosing_start: bool,
    },
    Select {
        target: Page,
        #[serde(default)]
        covered: bool,
        #[serde(default)]
        following: bool,
    },
    Root,
    ToMap,
    FromMap {
        target: Page,
    },
    ReturnTrip,
    Reconcile {
        previous: [bool; 3],
    },
    Journeys {
        cards: Vec<Card>,
    },
    Restore {
        cards: Vec<Card>,
        origin: Option<Page>,
    },
    Guide {
        card: Card,
    },
}

#[derive(Deserialize)]
pub(crate) struct Transition {
    state: State,
    event: Event,
}

impl Transition {
    pub(super) fn run(self) -> Value {
        let Self { mut state, event } = self;
        let mut effects = Vec::new();
        let mut handled = true;
        let prior = state.page;
        match event {
            Event::Open { card, duplicate } => {
                if card.kind.needs_map() {
                    state.page = Page::Map;
                }
                if card.kind == Time {
                    effects.push("resetTime");
                }
                if card.kind == Community && state.top() != Some(Explore) {
                    effects.push("enableOverlays");
                }
                if card.kind == Settings {
                    effects.push("applyCommunity");
                }
                if card.kind.needs_colours() {
                    effects.push("loadColours");
                }
                if !duplicate && !state.stack().last().is_some_and(|c| c.id == card.id) {
                    if card.kind == Follow {
                        effects.push("discardViewport");
                        state.stack_mut().retain(|c| c.kind != Follow);
                    }
                    if card.kind.is_trip() {
                        state.claim(state.page);
                    }
                    state.stack_mut().push(card);
                }
                if state.page == Page::Map {
                    effects.push("freeMap");
                }
                effects.push("dismissSearch");
            }
            Event::Back { pin, waiting, preview, choosing_start } => {
                let old = state.top();
                if pin || waiting {
                    effects.push(if pin { "cancelPin" } else { "cancelLocation" });
                    if old.is_none() {
                        effects.push("returnOuting");
                    }
                } else if old == Some(Details)
                    && preview
                    && state.stack().iter().rev().nth(1).map(|c| c.kind) != Some(Follow)
                {
                    effects.push("closePreview");
                } else if let Some(old) = old {
                    state.stack_mut().pop();
                    let top = state.top();
                    match old {
                        Time => effects.push("resetTime"),
                        Onboarding => effects.push("endIntro"),
                        Results => effects.push("clearResults"),
                        Details => {
                            effects.push("clearHighlight");
                            if top == Some(Outing) {
                                effects.push("restoreConnection");
                            }
                        }
                        Service => effects.push("clearService"),
                        Addon | Community | Outing | Fares => {
                            if old == Community {
                                effects.push("saveCommunity");
                            }
                            effects.push("clearAddon");
                        }
                        Search | Start => effects.push("clearSearch"),
                        Place => effects.push("clearPlace"),
                        _ => {}
                    }
                    if !old.over_map() {
                        if !choosing_start && (old == Results || (old == Start && top.is_none())) {
                            effects.push("returnOuting");
                        }
                        match top {
                            Some(Search | Start) => effects.push("showMatches"),
                            Some(Place) => effects.push("showPin"),
                            Some(Follow) if old == Results => effects.push("follow"),
                            _ => {}
                        }
                        if matches!(old, Service | Details | Board) {
                            match top {
                                Some(Results | Details) => effects.push("fitRoute"),
                                Some(Board) => effects.push("fitBoard"),
                                _ => {}
                            }
                        }
                        if matches!(old, Results | Service) && top.is_none() {
                            effects.push("restoreViewport");
                        } else if !state.stack().iter().any(|c| matches!(c.kind, Results | Details | Service)) {
                            effects.push("discardViewport");
                        }
                        if old == Settings || top.is_some_and(Screen::is_trip) {
                            effects.push("refreshPreferences");
                        }
                    }
                } else {
                    handled = false;
                }
            }
            Event::Select { target, covered, following } => {
                if !following && (covered || target == Page::Now) {
                    effects.push("clearAddress");
                }
                if target == Page::Now {
                    if following {
                        effects.push("dropPage");
                    }
                } else {
                    effects.push("openPage");
                }
                if target == prior && !following {
                    state.stack_mut().clear();
                }
                state.page = target;
                effects.push("dismissSearch");
            }
            Event::Root => state.stack_mut().clear(),
            Event::ToMap => {
                if prior != Page::Map && !state.stack().is_empty() {
                    state.stacks[Page::Map as usize] = std::mem::take(state.stack_mut());
                    if state.trip_at(Page::Map) {
                        state.origin = Some(prior);
                    }
                }
                state.page = Page::Map;
                effects.extend(["freeMapList", "raiseSheet"]);
            }
            Event::ReturnTrip | Event::FromMap { .. } => {
                let target = match event {
                    Event::FromMap { target } => Some(target),
                    _ => state.origin,
                };
                if let Some(page) = target {
                    if page != Page::Map {
                        let map = std::mem::take(&mut state.stacks[Page::Map as usize]);
                        state.page = page;
                        state.stack_mut().extend(map.into_iter().filter(|c| !c.kind.needs_map()));
                    }
                } else {
                    state.stacks[Page::Map as usize].clear();
                    effects.push("closeTrip");
                }
            }
            Event::Reconcile { previous } => {
                if let Some(page) = PAGES.into_iter().find(|p| state.trip_at(*p) && !previous[*p as usize]) {
                    state.claim(page);
                }
            }
            Event::Journeys { cards } => {
                let has_results = |p: Page| state.stacks[p as usize].iter().any(|c| c.kind == Results);
                let at = if has_results(prior) {
                    prior
                } else {
                    PAGES.into_iter().find(|p| has_results(*p)).unwrap_or(prior)
                };
                let stack = &mut state.stacks[at as usize];
                if let Some(i) = stack.iter().position(|c| c.kind == Results) {
                    stack.truncate(i);
                }
                if !stack.last().is_some_and(|c| c.kind == Outing) {
                    stack.clear();
                }
                stack.extend(cards);
                if state.trip_at(at) {
                    state.claim(at);
                }
            }
            Event::Restore { mut cards, origin } => {
                let map = &mut state.stacks[Page::Map as usize];
                cards.retain(|c| !map.iter().any(|m| m.id == c.id));
                cards.append(map);
                *map = cards;
                if state.trip_at(Page::Map) {
                    state.claim(Page::Map);
                    state.origin = state.origin.or(origin);
                }
            }
            Event::Guide { card } => {
                state.page = Page::Map;
                if let Some(i) = state.stack().iter().rposition(|c| c.id == card.id) {
                    state.stack_mut().truncate(i + 1);
                } else {
                    state.stack_mut().retain(|c| c.kind != Follow);
                    state.stack_mut().push(card);
                    effects.extend(["freeMap", "dismissSearch"]);
                }
            }
        }
        if !state.trip_at(Page::Map) {
            state.origin = None;
        }
        json!({"state":state,"effects":effects,"handled":handled})
    }
}
