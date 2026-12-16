# Live trip sharing ("Follow my trip")

Share sends a fixed copy of a journey ([journeys.md](journeys.md#sharing-a-journey-srcshared-journeyts)). **Share live**
sends a link that follows the trip: the people who open it see the journey on the map, where the traveller is on it,
when they arrive with any delay, and "Trip ended" once it is over. No account and no install: the link opens the app
in the browser.

| Part | Where |
| --- | --- |
| What is sent and when, what the one following reads (pure, tested) | `src/live-share.ts`, `tools/test_live_share.mts` |
| The button, the page that says what is shared, the chip, the card and the dot | `src/app/live-share-ui.ts` |
| The link `#live=<id>`, the journey opened as a shared one | `src/app/journey-nav.ts` (`openLink()`, `replan()`) |
| The relay on the engine: the RPCs, the token, the limits, the end | `kante/engine/crates/server/src/liveshares.rs` ([LIVE-API.md](../kante/docs/LIVE-API.md#live-trip-sharing-createliveshare-updateliveshare-endliveshare-getliveshare)) |

## The traveller

While a journey is followed (after Start), its action bar has **Share live** (only with an engine that lists
`live-share` in its features). It opens a page (a layer of its own: Back closes it) that says exactly what is shared
and for how long:

- the journey: its stops, lines and times;
- where the traveller is on it: on foot, on which ride, the last stop passed, where they are heading;
- when they arrive, with any delay;
- their **rough position** only if they switch it on there (off every time the page opens fresh). It is rounded to
  0.005° (about 500 m) on the phone, and again by the engine whatever the phone sent. Never their exact position.

Not shared: their name, their exact location, anything else on the phone. A journey planned from **Your location**
(or to it, the ends swapped) does not send that GPS fix as its start: the stop where its first ride is boarded stands
in for it (the last ride's stop for a destination), and the one following finds the same rides from there; a walk
only has no stop, and its start goes rounded to 0.005° (`liveEnds()`).

**Share link** starts the share on the engine (`CreateLiveShare`) and hands the link to the phone's share sheet (else
the clipboard). The link is the engine's page `https://<engine>/s/<id>` (12 characters; a shared journey's id has 10),
which leads to the app at `#live=<id>`; a development copy links to itself (`liveShareUrl()`).

While it is on, a **Sharing live** chip (rose: live) stands where the button was; it opens the same page, which then
says when it ends at the latest and has **Send the link again** and **Stop sharing**. Settings › Privacy has **Stop
sharing your trip** too.

### What is sent, and when

The phone works out where the traveller is on the journey it follows (`whereNow()`: GPS progress where there is GPS,
else the live timetable, as the progress bar does) and sends it in a few words (`compactProgress()`, a
`LiveProgress` of a few dozen bytes): the phase (on foot, on board, arrived), which ride, the last stop passed (its
place in the ride's stops and its name), where they head next, the expected and planned arrival, and the last walk's
length (`tail_s`, for the engine's own arrival, below).

`shouldSend()`: a new step (boarded, a stop passed, off, arrived) at once, but no sooner than 12 s after the last
update (the engine takes one every 10 s); a later or earlier arrival, or another rough position, after 30 s; and once
a minute all the same, so "Updated 1 min ago" stays true. Checked every 5 s while the app is open and in sight; a
phone in a pocket with the app in the background sends nothing (the engine's arrival covers that).

### When it ends

- **Stop sharing** (`EndLiveShare`).
- **The journey is closed** (at once), or another one is shown (within 5 s; a Replan is a new journey: share again).
  A journey is its rides and its destination, so two walks are two journeys. After a reload the journey comes back
  within seconds; with none on show for 2 minutes it is taken as closed.
- **30 minutes after the arrival**: the one the traveller reached (GPS, or the timetable without GPS), else the later
  of the expected arrival and now (a trip running late that still sends goes on).
- **12 hours** after it started, at the latest.
- **The engine restarted** (a deploy): live shares are kept in memory only, so they are gone; the next update is
  refused and the app says "Live sharing has stopped".

The engine ends it by the same rules even when the phone stops sending, and keeps nothing of it an hour after it
ended.

The id and secret token are kept on the device (`live-share` in [storage.md](storage.md)), so a reload of the
journey goes on sharing. Only that token updates or ends the share. **Other tabs** of the app see the same share (its
chip, Settings' Stop sharing) but leave it alone: only the tab that started it, or shows its journey, sends updates
and ends it when its journey is closed or not shown (`shareFate()`; which tab that is, `live-share-tab`, is kept for
the tab, so its reload goes on). A share no tab shows any more ends by itself, as above.

## The one following

`#live=<id>` opens as a shared journey does (`openLink()`): the engine's `GetLiveShare` gives the journey, which is
planned again and its connection picked by its rides (with the sender's walking settings), so the map shows the same
rides with their live vehicles. Above the journey's summary a card says:

- **Live trip**, or **Trip ended** ("The traveller stopped sharing, or the trip is over"; "This trip is not shared
  live any more" once the engine has none);
- on foot and where to, on board with the ride's line, the last stop passed and the next one, or arrived;
- **Arrives 18:42, 3 min late** ("on time", "2 min early");
- **Updated 1 min ago**.

The card and dot are for that journey: shown while the trip is planned and on the journey found by its rides (after a
reload too), not on another connection of the trip ("See available routes"); another destination is another trip,
and it is no longer followed.

A rose dot on the map marks the last stop passed on board, or the rough position when the traveller shared it (with a
halo for its 500 m).

**Which arrival.** The traveller's own (it knows the walks) while their last update is under 2 minutes old; after that
the engine's (`eta`, "from the live times"): the engine works it out itself from the live times of the journey's last
ride where it is left, plus the last walk, so the one following stays right when the traveller's phone sleeps or
loses its connection. The engine's is worked out at most every 20 s however many follow (`etaOf()`).

It asks again every 20 s while the page is in sight, at once when it comes back into sight, and never while it is
hidden; not at all once the trip has ended. "Trip ended" is said to screen readers.

**Back and reloads** ([back.md](back.md)): the link opens the trip's plan layer (its address stays `#live=<id>`), so
Back leaves it, and a reload plans it again from its history entry and follows it again. The traveller's page is a
layer too, which does not reopen.

## Privacy

What is shared and for how long is said on the page before anything is sent, and in Settings › Privacy. The engine
keeps only what the app sends (the journey, the progress above, and the rough position when chosen), in memory, for
at most an hour after the share ended. The address a share is started from is counted for an hour (at most 20 starts)
and not kept with the share.
