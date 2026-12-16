# Introduction for a first visit (onboarding)

A device that has not used the app before sees a short introduction before the map:
a welcome page and a demo, then the map. The two questions that used to come before the map (walking speed, access
needs) are a card after the first journey search now ([below](#the-two-questions-after-the-first-journey-search)), and
a new device starts [without add-ons](extensions.md#lean-by-default), which are suggested where they fit.

## Status (2026-11-23)

| Part | State |
|---|---|
| The introduction: welcome page, first-visit rule, the way into the app, "Show the introduction again" | **Complete and tested** (Chromium at phone size, light and dark) |
| The two questions as a card after the first journey search; the lean default | **Built and tested** (Chromium at phone size, light and dark; the rules in `tools/test_first_answers.mts`, `tools/test_lean.mts`) |
| The demo it shows: a journey in three acts (walk, tram ride, walk) on a tilted map | **Built and tested** (Chromium at phone size: playing, skipped, back gesture, reduced motion, map not loading) |

Nothing in the introduction waits on the demo: it can be skipped, and a demo that cannot load leads on to the map.

## Flow

1. **Welcome**: "Want to see what the app can do for you?" with "Yes, show me" and "Skip demo" (straight to the map).
2. **Demo**: a short journey in Bern fills the screen above a bottom bar, on a tilted map: the walk across
   Hirschengraben to the tram, the ride of one stop, the walk to the main station. The bar shows which of the three
   acts is playing; its button reads "Skip the demo" and becomes "Continue" on arrival. The back gesture also leads on.
3. **Open the map**: the location prompt comes only now (the welcome page says it is next, where it will be asked).

Finishing it (or skipping it) writes `onboarding` = `done` and, the first time, `first-answers` = pending (below).
Nothing else is kept.

## The two questions, after the first journey search

`src/app/first-answers-card.ts`, with what is kept and when it is due in `src/first-answers.ts` (tested in
`tools/test_first_answers.mts`). A small card above the journeys (the list to choose from, or the one journey when
there is no list), once a journey has been searched:

1. **Walking speed**: the five speeds of Settings (`walkKmh`) as one-tap chips (pressed buttons in a group), "Adjust to how I walk" (`autoSpeed`)
   as a switch beside them, and Next. A tap on a speed answers and goes on.
2. **Access needs**: `wheelchair`, `stepFree`, `fewerStairs`, `noEscalators`, `lowVision`, as toggles. A stricter need
   shows the milder ones as included, as in Settings. **Done** closes it; nothing switched on is a fine answer.

**Skip** (both steps) closes it too. Every answer is written straight into the settings (`SETTINGS.set`), the same
keys as when the questions were in the introduction, so nothing stored changed. When the card closes and the answers
changed how journeys are planned (speed, access needs), the journey on show is planned again, as when Settings closes;
the focus goes on to the first journey.

- **Who is asked**: only a device that has just finished the introduction (`first-answers` = `pending`, written by
  `finish()` the first time; shown again from Settings, it leaves what was answered or skipped). A device that answered them in the introduction of the
  version before has no `first-answers` and is never asked; `?intro=0` and links that skip the introduction do not
  ask either.
- **Not answered**: the card comes back on up to 3 visits (`MAX_VISITS`), then it is left alone; `done` and `skipped`
  are final. A visit that showed it keeps it until it is answered (also its last), and once closed it stays closed for
  the visit even when storage cannot be written. Not while a journey is followed. The settings are always there.
- The list is drawn again every few seconds (in German, French and Italian every time), so the card is built from its
  step (kept in memory), and whatever part of it had the focus has it again after each drawing (`data-fa`).

## Files

| File | Role |
|---|---|
| `src/onboarding.ts` | The pages and the demo (`startDemo`): the three acts and their map. Adds the row "Show the introduction again" to Settings. |
| `src/first-answers.ts`, `src/app/first-answers-card.ts` | The two questions after the first journey search: what is kept, and the card ([above](#the-two-questions-after-the-first-journey-search)). Its styles (`.fa-*`) are in `index.html`. |
| `src/first-visit-rule.ts` | Who is new: one rule for the `<head>` script and the add-on host ([extensions.md](extensions.md#lean-by-default)). |
| `onboarding.css` | Its styles, loaded only when the introduction shows. On a short, wide screen (a phone held sideways) the drawing is smaller: it alone filled the screen. |
| `index.html`, `<head>` | Decides whether it shows, covers the map until it is over (`:root[data-onboarding]`), and holds back the location prompt (`EARLY_GEO.start()`). |

## When it shows

`localStorage` key `onboarding`: `started` until the introduction has been finished, then `done`.

- A device with none of `app-settings`, `app-language`, `lastLocation`, `theme`, `event-preferences` is new and sees it,
  and keeps "no add-ons" in `app-extensions` at once (`src/first-visit-rule.ts`). Any of them means the app was used
  before: it is marked `done` without showing, and keeps the add-ons it had.
- `?intro` shows it again (dropped from the address afterwards). `?intro=0` switches it off, for tests and screen recordings.
- Settings › "Show the introduction again".
- If `onboarding.css` cannot load, or the page's script does not start (or fails before the introduction opens), the
  app starts as usual: the `<head>` takes the cover away at `DOMContentLoaded` unless the introduction has said it is
  showing (`EARLY_GEO.held`).

## The demo

One function in `src/onboarding.ts`, `startDemo(host, onState)`, is the only place that knows what the demo is.
It plays a fixed journey (no timetable request, the same at any time of day) in three acts inside `host`, on one
MapLibre map of its own with the app's map style, tilted, with the houses standing up. A card at the top says what the
app tells you at that moment; the map follows you and turns with the way you go.

| Act | What you see |
|---|---|
| 1 | Your blue dot walks from stop C across Hirschengraben to tram platform B (40 m), along the yellow line of the walk. |
| 2 | "Waiting for tram 9", then the dot becomes the tram's badge, the card says the app noticed that you got on, and the badge glides along the red track to Bern, Bahnhof: "get off here". |
| 3 | The dot steps off and walks across Bahnhofplatz and under the Baldachin to the main entrance (100 m): "You have arrived". |

The two walks are the routes the station router finds in `stations3d/bern.js` (stop C → stop B of Hirschengraben;
stop B of Bern, Bahnhof → in front of the main entrance), and the track is the tram track of that model; all three
are written into `src/onboarding.ts` in the model's metres, so the demo loads nothing but the map.

Before act 1 a page with the trip at a glance (the three legs, coming in slowly one after the other) covers the map
until it is there, and for long enough to be read; then it fades and the walk sets off. The map counts as there once
its style has loaded and the first tile of the base map has come. If that has not happened within 12 seconds
(`LOAD_MS`: no network, no WebGL, no tiles), the page stays with a line saying so, the button becomes "Continue", and
nothing more is built or run (a style that answers later is ignored).

Until November 2026 acts 1 and 3 were first-person walks in a 3D street scene, drawn by the first 3D station viewer
(`station3d.js`). That viewer was removed; the station view that remains opens only as a full-screen overlay of its
own, so the walks moved onto the demo's map.

**Hold to go faster.** A touch on the picture does not stop or turn anything. While a finger is held down anywhere on
the picture, or on the button at its right edge where the thumb rests, the whole journey runs twice as fast (`FAST`):
the walks, the ride and the pauses between them. Without a finger on it, it already plays at three times the pace it
was made at (`PACE`), so held down it is six times that. Fades and the trip at a glance keep their own length.

`onState` hears:

| State | Meaning for the introduction |
|---|---|
| `1`, `2`, `3` | That act begins: the bar marks it. |
| `'arrived'` | The journey is at its end (the last picture stays): the button becomes "Continue". |
| `'error'` | The map could not be shown: the button becomes "Continue". |

`over` resolves when the demo has gone (`finished`, `skipped`, `unavailable`); `close()` ends it from outside, and so
does the back gesture: the demo adds a history entry while it runs and takes it away again when it ends. That entry's
address has no `?intro`, so going forward to it after the introduction does not bring the introduction back on a
reload. Taking it away (`history.back()`) arrives later as a `popstate`; a demo started again before it has arrived
waits for it before adding its own entry, so it cannot be ended by the earlier one's. `arrived` and `error` exclude
each other. A different demo only has to be started inside `host` and report the same things.

With `prefers-reduced-motion` nothing moves by itself: the button reads "Next" and each press shows the next act as a
still picture (`next()`), then "Continue". Until the map is there, "Next" does nothing: no act is shown or announced
before its picture can be.
