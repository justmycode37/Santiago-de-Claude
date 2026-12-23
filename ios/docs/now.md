# Now

The first page: when to leave for work, for home and for the usual places, and what leaves from here ([layout.md](layout.md)). The files are in
`Santiago/Now/`, pure logic in its `Model/`.

## Which cards

`NowTargets` works them out on the phone, at most four, from what is kept there; nothing about them is sent anywhere but the plan requests.

1. **Work and Home**: Work first from 3 to 12 o'clock, else Home first.
2. **Saved journeys**: where they go; at their end already, the way back.
3. **What is searched most** (`HistoryLog.score`, used more than once lately): what was last used within two hours of this time of day goes first.
   Only while "Remember searches" is on.

A place within 250 m of you has no card, and each place has one. While the page is looked at the cards keep their order; coming back works it out anew.

## When to leave

`NowStore` asks for one plan a card, from where you are, leaving now, with the settings of the journeys (`JourneyTrip`). `NowOption` keeps of each journey what
the card says. Shown is the first to arrive of those that can still be reached; the walk to the stop counts, times are the live ones, and cancelled journeys or
missed changes are left out. Minutes are rounded down, and count without asking.

It asks only while the page is on show: again after 90 seconds, when no connection can be reached any more, 200 m further on, with other settings, or when the
page is pulled down; never the same card twice within 20 seconds, but for the pull. Leaving the page cancels it.

The last answers are kept on the device (`santiago.now.v1`) until their last connection has gone. Without a connection they are shown with their time, unless you
are somewhere else.

## First day, no position

Without Home and Work one quiet row offers them; with one of them, the other. Without a position there are no cards and no departures, but a row that asks for it
(or opens the iPhone's Settings once it was refused).

## Scenes

`now`, `now-first` (App/Shell/ShellScenes.swift), `now-no-location`, `now-offline`, `now-late` (`NowScenes`): cards with times counted from now, so that nothing
is asked for them. The departures below are real.

## Tests

`NowModelTests` (which cards, which connection, when to ask) with `scripts/test-logic.sh`; `NowStoreTests` (one plan a card, offline, moved, late, removed) in the simulator.
