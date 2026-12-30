use serde::{Deserialize, Serialize};
use serde_json::Value;

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Clone, Copy, Default, Deserialize, Serialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
enum Page {
    #[default]
    Now,
    Map,
    Explore,
}

const PAGES: [Page; 3] = [Page::Now, Page::Map, Page::Explore];

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Clone, Copy, Default, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
enum Screen {
    #[default]
    Other,
    Options,
    Saved,
    Language,
    Privacy,
    Addons,
    Fares,
    Ar,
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

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Clone, Copy, Serialize, Deserialize)]
struct Card {
    id: usize,
    #[serde(default)]
    kind: Screen,
}
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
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

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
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

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
pub(crate) struct Transition {
    state: State,
    event: Event,
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
enum Effect {
    ApplyCommunity,
    CancelLocation,
    CancelPin,
    ClearAddon,
    ClearAddress,
    ClearHighlight,
    ClearPlace,
    ClearResults,
    ClearSearch,
    ClearService,
    ClosePreview,
    CloseTrip,
    DiscardViewport,
    DismissSearch,
    DropPage,
    EnableOverlays,
    EndIntro,
    FitBoard,
    FitRoute,
    Follow,
    FreeMap,
    FreeMapList,
    LoadColours,
    OpenPage,
    RaiseSheet,
    RefreshPreferences,
    ResetTime,
    RestoreConnection,
    RestoreViewport,
    ReturnOuting,
    SaveCommunity,
    ShowMatches,
    ShowPin,
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Serialize)]
pub(super) struct Update {
    state: State,
    effects: Vec<Effect>,
    handled: bool,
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
                    effects.push(Effect::ResetTime);
                }
                if card.kind == Community && state.top() != Some(Explore) {
                    effects.push(Effect::EnableOverlays);
                }
                if card.kind == Settings {
                    effects.push(Effect::ApplyCommunity);
                }
                if card.kind.needs_colours() {
                    effects.push(Effect::LoadColours);
                }
                if !duplicate && !state.stack().last().is_some_and(|c| c.id == card.id) {
                    if card.kind == Follow {
                        effects.push(Effect::DiscardViewport);
                        state.stack_mut().retain(|c| c.kind != Follow);
                    }
                    if card.kind.is_trip() {
                        state.claim(state.page);
                    }
                    state.stack_mut().push(card);
                }
                if state.page == Page::Map {
                    effects.push(Effect::FreeMap);
                }
                effects.push(Effect::DismissSearch);
            }
            Event::Back { pin, waiting, preview, choosing_start } => {
                let old = state.top();
                if pin || waiting {
                    effects.push(if pin { Effect::CancelPin } else { Effect::CancelLocation });
                    if old.is_none() {
                        effects.push(Effect::ReturnOuting);
                    }
                } else if old == Some(Details)
                    && preview
                    && state.stack().iter().rev().nth(1).map(|c| c.kind) != Some(Follow)
                {
                    effects.push(Effect::ClosePreview);
                } else if let Some(old) = old {
                    state.stack_mut().pop();
                    let top = state.top();
                    match old {
                        Time => effects.push(Effect::ResetTime),
                        Onboarding => effects.push(Effect::EndIntro),
                        Results => effects.push(Effect::ClearResults),
                        Details => {
                            effects.push(Effect::ClearHighlight);
                            if top == Some(Outing) {
                                effects.push(Effect::RestoreConnection);
                            }
                        }
                        Service => effects.push(Effect::ClearService),
                        Addon | Community | Outing | Fares => {
                            if old == Community {
                                effects.push(Effect::SaveCommunity);
                            }
                            effects.push(Effect::ClearAddon);
                        }
                        Search | Start => effects.push(Effect::ClearSearch),
                        Place => effects.push(Effect::ClearPlace),
                        _ => {}
                    }
                    if !old.over_map() {
                        if !choosing_start && (old == Results || (old == Start && top.is_none())) {
                            effects.push(Effect::ReturnOuting);
                        }
                        match top {
                            Some(Search | Start) => effects.push(Effect::ShowMatches),
                            Some(Place) => effects.push(Effect::ShowPin),
                            Some(Follow) if old == Results => effects.push(Effect::Follow),
                            _ => {}
                        }
                        if matches!(old, Service | Details | Board) {
                            match top {
                                Some(Results | Details) => effects.push(Effect::FitRoute),
                                Some(Board) => effects.push(Effect::FitBoard),
                                _ => {}
                            }
                        }
                        if matches!(old, Results | Service) && top.is_none() {
                            effects.push(Effect::RestoreViewport);
                        } else if !state.stack().iter().any(|c| matches!(c.kind, Results | Details | Service)) {
                            effects.push(Effect::DiscardViewport);
                        }
                        if old == Settings || top.is_some_and(Screen::is_trip) {
                            effects.push(Effect::RefreshPreferences);
                        }
                    }
                } else {
                    handled = false;
                }
            }
            Event::Select { target, covered, following } => {
                if !following && (covered || target == Page::Now) {
                    effects.push(Effect::ClearAddress);
                }
                if target == Page::Now {
                    if following {
                        effects.push(Effect::DropPage);
                    }
                } else {
                    effects.push(Effect::OpenPage);
                }
                if target == prior && !following {
                    state.stack_mut().clear();
                }
                state.page = target;
                effects.push(Effect::DismissSearch);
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
                effects.extend([Effect::FreeMapList, Effect::RaiseSheet]);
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
                    effects.push(Effect::CloseTrip);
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
                    effects.extend([Effect::FreeMap, Effect::DismissSearch]);
                }
            }
        }
        if !state.trip_at(Page::Map) {
            state.origin = None;
        }
        crate::json(Update { state, effects, handled })
    }
}
