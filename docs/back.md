# Back, the address and reloads

Anything that opens over the map is a **layer**, and every layer has a **history entry of its own**. That covers the search, a planned trip, one of its journeys, a step of it, following it, the time picker, a place list and card, a category, the menu, a popup on the map, waiting for a tap on the map (a pin, Home), Settings and its pages, the intro demo, the 3D station view, and the add-ons' event page, scan and fares dialog. So:

- **Back closes the top layer, one at a time.** At the bare map, Back leaves the app.
- On phones, Back lowers the home sheet to the search field in one step, even from full height. Only the collapsed map is the root. The fixed desktop sidebar has no such step.
- An expanded journey or place sheet steps down before leaving its content. During guidance this brings back the compact instruction. Back again ends guidance and shows the itinerary. The map view chooser closes before its menu.
- An empty planner shares its entry with the first planned trip. Pending place and journey requests can be dismissed immediately. A response arriving later must leave the user's new screen alone.
- **A close button (✕, "back to the list", Escape, a tap on the map) leaves the same history as Back would have.** The page goes back in the history itself, so you never meet an entry for something already closed.
- **Forward opens again** what the entry had, where that can be done (see [below](#what-reopens)).
- **A reload keeps your place.** You get the same Settings page, event page or place card, and the same trip planned again with the same journey open. If you had pressed Start, it is followed again. The time picked, or "Leave now", stays too: a journey not among the first ones then (it has left, or was reached with "Later") is looked for at its own time and put into that list.
- **The address says where you are**: `#settings`, `#settings/language`, `#settings/addons`, `#event/<id>`. While one journey is on show, the address is its shared link `#r=…` (the [shared-journey format](../apps/web/src/shared-journey.ts), the same one Share sends). Copying the address therefore copies the journey.

## The mechanism

- `apps/web/src/layers.ts` is the rule as pure functions, tested in `apps/web/tests/test_page_ui.mts`.
- `apps/web/src/layers.ts` applies the rule to the page.

The entry's `history.state.layers` holds the whole stack, bottom first: each layer's kind, id, what reopens it (`d`) and its part of the address (`h`). It also holds `pos`, which tells which way the browser went, and `floor`.

Whenever the layers change, `planHistory` works out how to bring the history in line: go back *n* entries, then rewrite or add one. Two Chrome rules shape this plan:

- **Entries are pushed only in the tap that opens a layer.** Chrome marks entries a page adds without a tap as skippable ([history manipulation intervention](https://chromium.googlesource.com/chromium/src/+/main/docs/history_manipulation_intervention.md)), and Back then jumps past the whole app. So a layer swapped for another (the search becoming a trip, the menu becoming Settings) rewrites its entry with `replaceState` instead of going back and pushing.
- **Back is never trapped.** At the map there is no entry of ours left, and Back leaves. Pushing again in `popstate` would break Android's back preview and trip the same intervention.

When the browser moves on its own (Back, Forward, the address changed by hand), `arrive()` compares the entry with the layers on screen. The outcome is one of four:

| Outcome | What happens |
|---|---|
| Close | The extra layers close. |
| Reopen | The missing layers open again. |
| Stale | Forward led to an entry whose lower layers have changed since. The page goes back again. |
| Same | Nothing changes. |

**Floor.** An address typed into the bar (`…#event/x` pasted into a tab already on the app) makes an entry the page did not write. Its layers share that one entry. Closing one rewrites the entry instead of going back, because going back would leave the page. A fresh visit from a link instead gets one entry per layer above a bare-map entry, so Back walks down them as if they had been tapped open.

**Touch held.** On Android an edge swipe for Back can also reach the page as a short pan of the map, which closes the menu or the search. If the page then went back as well, that would make a second Back and leave the app. So the page's own back steps wait while a finger is down. After a cancelled touch (the system took the gesture), they also wait for the `popstate` that Back brings, the next tap or key, or 10 s at most.

**`hasUAVisualTransition`.** When the browser has already slid in a picture of the page before, `ua-back` is set on `<html>` for two frames, and CSS switches transitions off. The sheet is then not animated a second time.

## Using it

For a part of the page (`apps/web/src/app/…`):

```ts
const L = LAYERS.kind('time', { close: closeTimeSheet, reopen: (p) => …, within: ['plan'] });
L.open({ d, h });   // as it opens (again later: its entry is rewritten with what it shows now)
L.close();          // its close button: it and everything above close, the history goes back
L.closed();         // it closed by itself (shared code path): the history follows
L.out();            // it gave way under layers that stay open: only its entry goes (open() puts it on top again)
```

- `close` closes the layer on the screen and must not touch the history.
- `reopen` returns `false` when the layer cannot be opened again.
- `within` names the layers it belongs to; closing with them is left to their close. A step closes with its journey this way.
- `stays` keeps it open when a layer under it closes by itself. Only the search uses it.

`popupLayer(popup, kind)` makes a maplibre popup a layer. `LAYERS.readAddress(rank, url => [...])` says which layers a link asks for.

For add-ons, `ctx.layer(kind, spec)` and `ctx.readAddress(rank, read)` do the same, and both are undone when the add-on is switched off ([extensions.md](extensions.md)): only its own layers go, and Settings over them stays. Add-ons start after the page does. Until `settle()`, a reload's layers and a link that belong to an add-on wait for it. A link to an add-on that is off opens Settings › Add-ons and offers to get it (`onUnclaimed`).

The old deep links work as before: `#settings`, `#event/<id>`, `#s=`/`#r=`/`#journey=`, `?kante`, `?dev`, `?intro`, `?ar…` and the manifest's `start_url`.

## What reopens

**Reopen on Forward and reload:**

- the home sheet at its previous height
- Settings and its pages
- the event page (once the Events add-on is on)
- the trip, planned again
- the open or followed journey, found among the new journeys by its rides, the same way a shared link finds its journey
- a place card in its list, on Forward (a reload brings back neither: the list's results are not kept)

When the journey isn't offered any more, the trip's list opens with a note. A [saved journey](search-history.md#saved-journeys) opens the same way, as the trip with that journey open above its list. A trip planned from *Your location* waits up to 5 s for a fix, and starts from there; a followed journey is looked for at once from where it began, as you may be on its train by now.

**Don't reopen** (Back closes them, Forward skips them): a step of a journey, the time picker, popups, a pin or Home waiting for a tap on the map, the menu, a category, the search, the intro demo, the 3D station view, scan and the fares dialog, the "Already on board?" card. These show moment-to-moment state, or only make sense with what is under them; a step comes back as the whole journey. A reload drops what lies above such a layer too, so the card closes, and its search ends, when a journey opens or is followed (`endOnboard()` in `apps/web/src/app/sheet-content.ts`).

## Android back preview

Chrome on Android calls the preview **BackForwardTransitions**: during the swipe, a picture of the entry before slides in. The facts below come from Chromium's source and commit history, as of late 2026. The official docs say nothing about when it applies.

### When Chrome shows it

- **Releases.** It was rolled out by experiment from M136 ([40848fe](https://chromium.googlesource.com/chromium/src/+/40848fedf9176978027f9ed50f57093991c735a4)) and is on by default from M141 ([57cb740](https://chromium.googlesource.com/chromium/src/+/57cb7400307a722c6808909d936953a8e0b2846f)). The flag was removed in M143 ([c15545a](https://chromium.googlesource.com/chromium/src/+/c15545a7333c8b2705aa9b9587e2dbf08454e9ae)).
- **Device conditions.** It needs gesture navigation, Android 14 or newer, at least 7200 MB of RAM (in practice 8 GB phones), and reduced motion off ([navigation_transition_config.cc](https://chromium.googlesource.com/chromium/src/+/main/content/browser/renderer_host/navigation_transitions/navigation_transition_config.cc), [GestureNavigationUtils.java](https://chromium.googlesource.com/chromium/src/+/main/chrome/android/java/src/org/chromium/chrome/browser/gesturenav/GestureNavigationUtils.java)).
- **`pushState` entries are previewed too.** Chrome screenshots the page just before a same-document navigation ([navigation_transition_utils.cc](https://chromium.googlesource.com/chromium/src/+/main/content/browser/renderer_host/navigation_transitions/navigation_transition_utils.cc)), so swiping back on a sheet shows the map as it was before the sheet opened.
- **At the first entry there is no page preview.** On Android 16+, when Back would minimise the app, Chrome hands it to the system's back-to-home animation. Installed PWAs work the same way through the custom-tab activity ([CustomTabActivityNavigationController.java](https://chromium.googlesource.com/chromium/src/+/main/chrome/android/java/src/org/chromium/chrome/browser/customtabs/content/CustomTabActivityNavigationController.java)).

### What breaks it

- **An open `CloseWatcher`, modal `<dialog>` or `popover=auto`.** These take Back before the history does, so there is no preview ([HTML close requests](https://html.spec.whatwg.org/multipage/interaction.html#close-requests-and-close-watchers), [BackPressHandler.java](https://chromium.googlesource.com/chromium/src/+/main/components/browser_ui/widget/android/java/src/org/chromium/components/browser_ui/widget/gesture/BackPressHandler.java)).
- **Pushing again in `popstate` to trap Back.** The page snaps back after the peek, and the next Back skips the app.

### Adopted

- One `pushState` entry per layer, pushed in the opening tap, so each Back has a real entry to preview.
- Swaps go through `replaceState`, and Back is never trapped at the root.
- `ua-back` skips our own transition when `hasUAVisualTransition` is set.

### Not adopted

- **A permanent close watcher for the sheets** would prevent the browser's preview. The initial home sheet uses a temporary `CloseWatcher` where supported because Chromium can skip the app's new history entries before the first interaction. It is removed when the sheet lowers or another layer opens. The fares add-on also uses a modal `<dialog>`.
- **The Navigation API's `intercept()`.** It is in every engine as of 2026, but nothing in Chrome's preview code reads it, and `popstate` already carries `hasUAVisualTransition`.
- **Our own swipe-to-close animation.** The system's preview is the one people know.

## Checked, and what still needs a real phone

The browser checks ran at phone size (412×915):

- **Menu, Settings, Language.** Menu → Settings → Language, then reload, Back, Forward and the ✕ buttons, the Language back button, and Menu → Add-ons with Back twice.
- **Search and journeys.**
  - search → result → journey → step → Start, then a reload while following, then Back ×3 and Forward ×2
  - journey ✕ then Forward
  - the time picker
  - the menu over a trip
- **Links.**
  - a `#r=` link typed into the bar (floor), then Back to the trip before
  - a fresh `#settings/language` link
  - `#event/<id>`, with the add-on off (offered) and on (reloads too)
- **Place card.** Pizza list → card → Back → Forward → Back → Back.
- **Map pick.** A pin armed, then Back, or a tap on the map (the trip takes the pick's entry), then Back and Forward. Saved places' Home picked on the map: the search's entry becomes the pick, Back cancels it, and a tap saves Home and leaves the map's entry.
- **Saved places from Settings.** Set or Change for Home or Work: Settings' entry becomes the search's, Cancel leaves the search open, and a spot picked on the map saves it and leaves the map's entry.
- **A refused choice.** The start set to the trip's own destination: the toast, and the search's entry goes while the trip stays.
- **Simulated clock.** With `?clock=` the address loses it and keeps its Back state; a journey reopened by a reload is the same one at the simulated time.
- **The rest.** The pin popup, the intro demo, and the 3D station view.

On the Android emulator (Android 16, gesture navigation, Chrome 133, 2 GB), edge swipes and the Back key took each of these down one layer at a time, and leaving at the map works:

- the intro demo
- Settings → Language
- menu
- search with the keyboard up
- trip → journey → Start, then follow → journey → trip → map → out

This emulator is too old and too small for the preview.

**Still for an 8 GB+ phone on Android 14+ with gesture navigation and Chrome 141+, in a tab and as the installed app:**

1. The swipe peeks at the map without the sheet, and letting go closes just that sheet, with no second slide-out.
2. Cancelling a swipe halfway leaves everything as it was. A tap afterwards must not close anything by itself.
3. A swipe on the bare map plays back-to-home (Android 16) and leaves.
4. The fares dialog: one swipe closes it, and the next swipe closes what was under it.
5. With 3-button navigation and with reduced motion on, Back behaves the same, without the preview.
