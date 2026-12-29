# The vehicle someone sits in

From the phone's own movement the app knows, seconds after it leaves, which vehicle its owner sits in. The vehicle is then drawn where the phone is, its times follow from
that place, and the word "Get off now" comes as it rolls into their stop.

The rules are in `engine/rust/crates/rules/src/own.rs` (which vehicle, where, when at its stops, when they are off it) and `get_off.rs` (the notice). They run on the device.
Positions are in no request, no log and no error.

| | Uses | Says "Get off now" |
| --- | --- | --- |
| iPhone | its own Swift (`OwnTracker`, `GetOffNow`), which the Rust was written after | also with the phone locked |
| Website | `apps/web/src/own.ts`, `app/own-vehicle.ts` (map), `app/own-ride.ts` (followed journey) | only while the page is open: [below](#on-the-website) |
| Android | `tracking/OwnVehicle.kt`, `tracking/OwnRide.kt` (followed journey), `map/OwnOnMap.kt` (map) | also with the phone locked: [below](#on-android) |

**On the website and Android all of it is off** until it has proven itself on real rides: no detection, no other times, no other dot, no "Get off now", no faster GPS. On the website `?own=1` turns it on for a visit, on Android a build with `-PsantiagoOwnVehicle=true`.
[What is open before that](#open-before-switching-on).

## What is asked

`{"own":{"tracker":1,"ask":"fix","with":{"engine":…,"device":…}}}`. `engine` is the engine's clock as the last answer has it, `device` the device's, both in seconds. Hops and plans
name times by the engine's clock, fixes and steps by the device's.

| `ask` | `with` | Answer |
| --- | --- | --- |
| `know` | `near`: the vehicles of an answer (`id`, `hop`, `length`, `isLive`) | status |
| `plan` | `plan`: the ride of the followed journey with its hops, or null | status |
| `fix` | `fix`: `at`, `accuracy`, `t`, `speed`, `course`, `speedAccuracy`; `shown`: how far along its hop the map has each vehicle; `dot`: where the map has them | status |
| `step` | `n`: steps counted so far, `up`: metres climbed, `t` | status |
| `walks` | they are on the ways of a station. `steps`: counted there so far; `isProven`: something else shows that they walk | `left`: they are out of it; status |
| `show` | | where it is drawn now, and where in it they sit; null: in none |
| `times` | | when it is at its next stops; null: in none |
| `status`, `reset`, `forget` | | `reset` keeps the plan |

The status has `id` (null until it is clear), `isGoing` (they go in some vehicle), `isLooking` (tell of the vehicles around), `isNearExit` (count steps now), `wantsGps`, `waits` (the stop
where it stands), `stands` (the same, but only once nothing else explains it: a train may be held at a signal before the platform), `isAboard`, `out`, `gotOff` (at their stop) and `gotOffEarly`
(on foot at one before it).

`{"get-off":{"sync":{"state":…,"looks":[…],"now":…}}}` answers with the new `state` and `orders`. A look's `seen` has the metres `left`, the `speed`, the `usual` speed on the last stretch, and how long (s) a train has `stood` of which the tracker knows nothing. Orders: `book` a notice (`at`: null for at once) or `cancel` it.

## The same as in Swift

The iPhone's tests make up some 3,000 rides: beside a car, in tunnels, standing, in the wrong vehicle, walking away. [tests/own](../engine/rust/crates/rules/tests/own/README.md) records what Swift
thinks at each moment, and Rust goes through the same. Of 3,039 rides with 169,128 moments one differs, by twelve seconds; the numbers differ by 0.0005 at most, the files' rounding.
The Swift compared with is the one of 29 December 2026 (666c8723d). What it changed that evening (b6189d2ed) is not in the Rust yet: a halt is held before the stop only until its time, who got off is not put back, and a tram that has gone is missed sooner.

What is not the same, and why:

- A train that goes on under another number is taken for the next one only at the stop where the number changes. The Swift does so as soon as the plan names it.
- A vehicle whose time is over ends with the next question of any kind, even where no map draws it.
- **That one ride.** A ride that is no longer the plan keeps, in Swift, the hop it was told of before it was one. The same answer then teaches it nothing, and its way lacks the piece it is on
  until something in the answer changes. Rust forgets that hop with the plan.
- **Left out**, as only the iPhone has the data: tables of how each train type accelerates, tracks beyond a terminus, loops and ropes of funiculars, the side of the road, and where in a station each
  train halts.
- **Order.** Of vehicles as likely as each other Swift takes them in a dictionary's order, which is another one at each start. Rust goes by their names.
- **Kept as it is:** where a tram or bus has not yet stood at a stop with them, Swift's `max(-4, .nan)` takes 4 off its score. Rust does the same. It looks unintended.

## On the website

- It begins as soon as the page has fixes faster than a walk, or a journey is open. Without the rules' file, a fix or a vehicle near, all is as without it.
- Without `?own=1` none of it begins (`ownOn` in `app/own-vehicle.ts`, `test_own_off.mts`).
- Vehicles are known where the map asks for them: from zoom 14 on, and at any zoom those of an open journey. While one is followed the others stay on the map.
- Somebody who goes in a vehicle looks at where they are: what the map asks for then is answered on the device, where the timetable is open in the browser.
- The followed ride goes by the place of its vehicle. What the engine answered is kept beside it (`answered` in `said.ts`): the engine is asked with that, and it holds again once the place makes no times any more.
- "Get off now" is in the header, said aloud, and buzzes where the browser can (not on an iPhone). With another app in front it is a notification, if those were allowed for the site. Said too early, it goes from both, and comes again with a new word.
- **A locked phone** puts the page to sleep: no fixes, no timers. The page keeps the screen on while a journey is followed, and says that it has to stay open. It promises nothing beyond that.
- No steps are counted: browsers tell of none. Who has got off is known by the fixes.
- Who gets off before their stop is not told so, as the iPhone does (#891).

## On Android

- Off but for a build with `-PsantiagoOwnVehicle=true` (`OwnSwitch`). With it off no rule is asked, nothing booked, and the fixes come as often as ever.
- One `OwnVehicle` for the app (`Follow.own`) takes every fix the app has anyway: on screen, and from the foreground service of a followed journey behind other apps or with the phone locked. It asks for no permission.
- The map tells it of the vehicles it draws. With the map out of sight `Follow` asks the engine in the app for those around, never the server.
- The followed trip goes by the place of its vehicle. The journey that is kept and asked about keeps the engine's times, so nothing worked out from a position is sent. The details of a followed journey show the engine's times.
- "Get off now" is booked as an exact alarm for the time the vehicle is expected, and moved as that changes. If it stands at their stop earlier, the notice comes at once and the alarm goes. Both share one claim, so it
  comes once. Without the service (location refused behind other apps) the alarm stays at the last time known. Without the right to exact alarms Android may deliver it late.
- Steps are counted near their stop only, from the accelerometer and barometer.
- The engine's library is missing on 32-bit phones: all is as without it there.
- The [3D terrain](map-terrain.md) still draws the vehicle by its times (#889).
- Who gets off before their stop is not told so, as on the website (#891).

## Open before switching on

- The parity with the iPhone is measured on made-up rides. No real ride has been made with the website or Android.
- Who gets off before their stop is not told so (#891).
- Without a followed journey a vehicle that no fix has confirmed is kept for half an hour, with one for an hour.
- Words for the settings: "Vibrate before your stop" says nothing yet of the second notice, nor that the page has to stay open.
