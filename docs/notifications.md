# Notifications

What the app tells you about a trip while you are not looking at it, on Android and on the web (an iPhone included).

| | Android app | Web and iPhone |
|---|---|---|
| Who notices | the app itself, on the phone (`src/app/trip-reminders.ts`, its `Remind` plugin) | the Kante engine, which sends Web Push to the browser (`kante/engine/crates/server/src/push.rs`) |
| Time to leave | the bell beside "Leave in 12 min" | the same bell |
| Your stop next | "Vibrate before your stop" | the same setting, with Settings › *Notifications while you travel* on |
| A ride cancelled, on another platform | Settings › *Trip on the lock screen* | Settings › *Notifications while you travel*, which also says when a ride is late |
| Works with the screen off | yes | yes, as long as the browser's push service reaches the phone |

The two never both notify: a browser with the Android app's plugin is never offered Web Push (`pushOffer` in
`src/push-watch.ts`).

## On the web

### Asking

Nothing is asked as the page loads. The browser's permission is asked on a tap: on the bell, or on the switch
*Notifications while you travel* in Settings (shown only when the engine sends push, `GetMeta` lists `push`, and
the browser has `PushManager`, a service worker and `Notification`). What a tap does (`pushOffer`):

- **iPhone or iPad in a Safari tab**: Web Push only comes to the app added to the Home Screen (iOS 16.4 and later).
  The tap says how (Share › Add to Home Screen, then open it from there), and so does the line under the switch.
- **Added to the Home Screen, iOS before 16.4**: says it needs iOS 16.4 or later.
- **Notifications blocked for the site**: says where to allow them; the switch goes back off.
- **Otherwise**: asks for the permission, then subscribes with the engine's VAPID key (`GetMeta` → `push_key`). A
  subscription made with another key (the engine's key changed) is replaced.

While the clock is simulated (developer tools) nothing is offered: the engine follows real time.

### What the engine is asked

`src/app/web-push.ts` keeps one watch per browser, for the journey on show:

- **when**: the bell is set (until the time to leave), or a trip is followed with the setting on (`wanted` in
  `src/push-watch.ts`). In a browser the bell is offered only for a journey with a ride (the engine watches rides),
  and shows as set only once the engine has the watch;
- **what**: each ride (trip id, service day, where it is boarded and left, the line and stop names the app shows, the
  word for the platform, the times and platform as the app last saw them), whether to remind to leave and how long
  before, whether to say "your stop next", whether to say changes and from how many minutes late (5), the language
  of the notifications (the app's: English, German, French or Italian), and the journey's link (`#r=…`, made from
  the journey, not read off the address bar, which is another while Settings is open: a tap opens it);
- **ended**: following stops, the bell is taken back, the journey closes or the setting is switched off:
  `UnwatchTrip`. After the trip the engine ends it by itself (below).

A change of the journey (another connection, a ride added) sends the watch again; the engine replaces the one
before, as one subscription has one watch, and keeps what was said when the same rides are asked for again (a
reload). All the tabs of a browser share that one watch, so only an end takes it back, and only the one this tab
asked for while it is still the browser's last (`watchStep`; the last kept as `web-push-watch`, store.ts): a page
just opened, a tab on the map, a reload before the journey is planned again, or another connection looked at while
the bell is set for one leave it as it is. A failed call is tried again after 30 s, at once on a tap.

Notifications blocked in the browser's settings after the switch was turned on: the switch shows off as Settings
opens.

### The notifications

The service worker (`src/sw/sw.ts`, `src/push-note.ts`) shows each push message: title, text, the app's icon, and
one tag per trip, so a newer notification replaces the one before instead of piling up. Where the browser has
notification actions (not Safari) there is a *Show the trip* button. A tap focuses the app's window if one is open (on
the journey's address) or opens the app at it.

The engine says (`check` in `push.rs`):

- **Leave now**: a minute before the time to leave, the time the bell shows (the departure, as live data has it,
  less the walk there).
- **Get off next**: when the stop before yours is left, or 2 minutes before arriving on a ride with no stop
  between. Not for a ride you stay on board into the next (`WatchedRide.seated`).
- **Cancelled**: a ride still ahead (until 2 minutes after its departure) is cancelled. With the bell alone (not
  following), the first ride's cancellation is said, instead of the reminder to leave for it.
- **Another platform**: a ride not yet left departs from another platform than the one last said.
- **Late**: a ride not yet left is late by the threshold or more; said again once the delay has grown by 2 minutes.

What is due in one check goes out as one notification (the most urgent title, the texts joined). A change taken
back (a cancellation lifted) is not news.

## Privacy

What leaves the phone for the engine, and what the engine keeps:

- **Kept, while the watch lasts**, in `<data>/state/push-watches.json` on the engine's machine (mode 600, written
  whole, so a restart or a deploy loses none):
  - the push subscription: an address at the browser's push service (Google's, Mozilla's, Apple's or Microsoft's)
    and the two keys that encrypt messages for it. The address is long and random; it names no person, but it is
    what lets anyone holding it send to that browser, so it is not logged and not returned by any call;
  - the rides of the one trip watched, with the words above (line, stop names, platform word) and the
    page's address for the journey;
  - what has been said (the last delay and platform, whether the reminder went out), so nothing is said twice;
  - when the watch was made and when it ends.
- **Not kept**: no account, no location, no IP address (the client's address, as the proxy in front passes it on, is only counted, in memory, for an hour, to limit writes), no
  history of trips once a watch ends.
- **Ends**: on `UnwatchTrip`, an hour after the last ride arrives (as live data has it), two days after it was made
  at the latest, or when the push service says the subscription is gone (404 or 410: the browser unsubscribed or
  the site's permission was taken back).
- **The push service** (not the engine's operator) carries each message; it sees which engine sends to which
  browser and when, but not the text: messages are encrypted end to end (RFC 8291), and carry only a title, a text,
  a tag and the page's address.

## Limits

At most 10 000 watches on one engine (`RESOURCE_EXHAUSTED` beyond; the app tries again every 30 s); 120
`WatchTrip` calls per client address and 20 000 in all per hour; checked every 15 s; messages sent only to the four
push services above. Without a VAPID key the engine sends nothing: `GetMeta` lists no `push` and the app offers
nothing. Setting a key up: [deploy/README.md](../deploy/README.md#web-push). The calls: [LIVE-API.md](../kante/docs/LIVE-API.md#watchtrip-and-unwatchtrip--notifications-on-the-web).

## Tests

`tools/test_push.mts` (when to offer, what is asked, the notification shown, the window a tap opens); in the engine,
`cargo test -p kante-server`: the RFC 8291 example message byte for byte, the VAPID token, and when each
notification comes due (`push.rs`).
