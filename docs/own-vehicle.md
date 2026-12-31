# The vehicle someone sits in

From the phone's own movement the app knows, seconds after it leaves, which vehicle its owner sits in. The vehicle is then drawn where the phone is, its times follow from
that place, and the word "Get off now" comes as it rolls into their stop.

The rules are written once, in `engine/rust/crates/rules/src/own.rs` (which vehicle, where, when at its stops, when they are off it) and `get_off.rs` (the notice). They run on the device, in all three apps.
Positions are in no request, no log and no error.

| | Tells the rules and draws what they say | Says "Get off now" |
| --- | --- | --- |
| iPhone | `Live/OwnVehicle.swift` (app), `Live/Model/OwnTracker.swift`, `OwnWay.swift`, `OwnPlan.swift` (to and from the app's own types) | also with the phone locked |
| Website | `apps/web/src/own.ts`, `app/own-vehicle.ts` (map), `app/own-ride.ts` (followed journey) | only while the page is open: [below](#on-the-website) |
| Android | `tracking/OwnVehicle.kt`, `tracking/OwnRide.kt` (followed journey), `map/OwnOnMap.kt` (map) | also with the phone locked: [below](#on-android) |

It is on in all three, for everybody who lets the app know where they are. "Get off now" comes only with "Vibrate before your stop" on. To look for a fault it can be left out: on the website with `?own=0` for a visit, on Android in a build with `-PsantiagoOwnVehicle=false`.
[What is still open](#still-open).

## What is asked

`own/wire.rs` has every question and answer. `npm run shared` makes the clients from it: `own-wire.ts`, `OwnWire.swift` and `OwnWire.kt`.

| Question | For |
| --- | --- |
| `track` | What happens to one traveller's tracker (`op`), and what is thought then |
| `nearby` | Which of the vehicles of an answer are worth telling it of. Only those need the rest of what `know` takes |
| `prepare` | The ride of a followed journey as `plan` takes it: from its trip as the engine answered it last, else as it was planned |
| `select` | Which ride of the journey they are in, or get into next: the one to look for first. None where that one is `cancelled`: what comes in its place has to show itself, as any other vehicle, and no later ride is looked for in it |
| `correct` | The times that the place of the vehicle makes, stop by stop, and whether they are worth drawing the journey anew |
| `geometry` | A piece of the way, to draw the vehicle on. It holds until `revision` in an answer to `track` is another one |
| `lay` | The hops of vehicles or of a plan on the surveyed tracks, before `track` is told of them |
| `ridden` | Such a piece as the record of [the shared fleet](shared-logic.md#trains-on-their-tracks) takes it |

`track` has `engine`, the engine's clock as the last answer has it, and `device`, the device's, both in seconds and both *now*. Hops and plans name times by the engine's clock, fixes and steps by the device's: they keep the time at which they were measured, however late they are told of. The rules go over from one engine's time to the next without a jump, and on where the device's clock is put back.

Without `device`, `engine` is a moment on the tracker's own clock already, and so are the times of fixes and steps. The iPhone does it so: it writes its rides down with those times (`RideLog`) and goes through them again with the same questions. Its clock comes from the op `clock`.

| `op` | With | |
| --- | --- | --- |
| `know` | `near`: the vehicles of an answer (`id`, `hop`, `length`, `isLive`, `likely`) | |
| `plan` | `plan`: from `prepare`, or null | |
| `fix` | `fix`: `at`, `accuracy`, `t`, `speed`, `course`, `speedAccuracy`; `shown`: how far along its hop the map has each vehicle; `dot`: where the map has them | |
| `attach` | `shown` of the one vehicle just found | Instead of `shown` with each fix, for a map that is slow to say it: with `probe` the answer to `fix` has `needsMap` when it is wanted |
| `step` | `steps`: counted so far, `up`: metres climbed, `t` | |
| `motion` | `felt`: what the phone feels (`t`, and `x`, `y`, `z` with gravity, m/s²), piece by piece; `up` | `step`, for a phone whose system counts none: the rules count them (`indoor/steps.rs`) |
| `walks` | They are on the ways of a station. `steps`: counted there so far; `isProven`: something else shows that they walk | `left`: they are out of it |
| `show` | | Where it is drawn now (`seq`, `share`, `at`, `course`, `speed`) and they in it (`dot`; `elsewhere`: a fresh fix has them somewhere else) |
| `times` | | When it is at its next stops, steady to the minute |
| `status`, `reset`, `forget` | | `reset` keeps the plan. `forget` ends the tracker |

Each answer has `id` (null until it is clear), `isGoing` (they go in some vehicle), `isLooking` (tell of the vehicles around), `isNearExit` (count steps now), `wantsGps`, `waits` (the stop
where it stands), `stands` (the same, but only once nothing else explains it: a train may be held at a signal before the platform), `isAboard`, `out`, `gotOff` (at their stop) and `gotOffEarly`
(on foot at one before it). An app needs no other `op`. Those there are, by who asks them:

| `op` | For |
| --- | --- |
| `clock`, `sense` | The iPhone, whose clock and need of fixes are asked apart from its tracker |
| `said`, `rawTimes`, `place` | The iPhone's recordings and its camera, which goes ahead of the dot |
| `begin`, `advance`, `leave`, `steady` | Tests alone, which drive a vehicle by itself |

`{"get-off":{"sync":{"state":…,"looks":[…],"now":…}}}` answers with the new `state` and `orders`. A look's `seen` has the metres `left`, the `speed`, the `usual` speed on the last stretch, and how long (s) a train has `stood` of which the tracker knows nothing. Orders: `book` a notice (`at`: null for at once) or `cancel` it.

## What is left to an app

One more app needs these, and no rule of its own:

- **Tell**: each fix, each answer with vehicles, the trip of the followed journey, and while `isNearExit` their steps: as its system counts them (`step`), or what the phone feels (`motion`).
- **Both clocks**, and `reset` when the app goes on at another time or may not know where they are any more. With it goes at once what was made of it: the vehicle and the dot, the times by its place (the engine's hold again), and the notice if it is being said.
- **Look** once a second while something is followed, for `gotOff` and the times, and ask for closer fixes while `wantsGps` (the need `vehicle` of the shared location plan).
- **Pass on** to the followed journey (`tracking`) what it says: `detected`, `watched`, `carriedOn`, `underWay`, `standing`, `gotOff`, `early`. What follows from it is decided there.
- **Draw** the vehicle at `share` of the piece, and the dot at `dot`.
- **Its length**: the one it is drawn with, the operator's own vehicle where that is known. The rules take that of a followed ride from `prepare` alone, not from `know`.
- **Ask** `select` for the ride with all legs of the journey, and tell the tracker of that one alone. A train that changes its number is one ride (`group`) of several legs.
- **Book and say** the notice, and keep its `state` with the journey. Who has it switched off is told nowhere: neither on the screen nor aloud nor by a notification, and what is being said goes as it is switched off.
- **Permissions**, the switch, and running on in the background.

It also tells of what it has in its files and answers. All three apps tell all of it, and each part may be missing:

| | Of what | Without it |
| --- | --- | --- |
| `survey` of a way | The tracks it is drawn on, with how fast trains may go there (`limits`), both from [`lay`](shared-logic.md#trains-on-their-tracks) | The engine's line; a train runs as on most lines |
| `marks` of a hop | Where the cab of a tram of its line halts at its two stops and the one after them | Its middle halts at the stop |
| `likely` of a vehicle | How the engine found a train's times, by the names of its `Vehicle` | The times as they were told |

From these the rules work out what no app has to know: how a train runs between two stops (`vehicle_map/run.rs`), when it most likely leaves and comes (`vehicle_map/likely.rs`; not for the ride of the journey, whose times are the same everywhere), and where the middle of a vehicle of its
length halts as it is drawn (`Way::stand`). That is the very place at which the map's fleet has it.

`stands` in `track` and `run` of a way tell the rules such a thing outright. Only the iPhone's recordings from before 31 December 2026 do.

## The same as it was in Swift

The iPhone had a tracker of its own, which the Rust was written after and is held to. Its tests made up some 3,000 rides: beside a car, in tunnels, standing, in the wrong vehicle, walking away. [tests/own](../engine/rust/crates/rules/tests/own/README.md) has what the last Swift (47f531710)
thought at each moment, and Rust goes through the same. Of all 3,039 with their 168,981 moments one differs (below), and in the others no place by more than a millimetre and no time by more than a millisecond.

What is not the same, and why:

- A train that goes on under another number is taken for the next one only at the stop where the number changes. The Swift did so as soon as the plan named it.
- A vehicle whose time is over ends with the next question of any kind, even where no map draws it.
- **That one ride.** A ride that is no longer the plan kept, in Swift, the hop it was told of before it was one. The same answer then taught it nothing, and its way lacked the piece it is on
  until something in the answer changed. Rust forgets that hop with the plan.
- **Order.** Of vehicles as likely as each other Swift took them in a dictionary's order, which is another one at each start. Rust goes by their names.
- **Kept as it was:** where a tram or bus has not yet stood at a stop with them, Swift's `max(-4, .nan)` took 4 off its score. Rust does the same. It looks unintended.

**Rides that were recorded** on an iPhone (`RideLog`) are gone through again with the same rules (`TripReplay`, `RideLogTests`). A recording now also has where the map had the dot; older ones without it are read as before.

## On the website

- It begins as soon as the page has fixes faster than a walk, or a journey is open. Without the rules' file, a fix or a vehicle near, all is as without it.
- A vehicle that an answer has only half of (no stop it comes from or goes to, no number of that) is left out, and the others are told of all the same.
- With `?own=0` none of it begins (`ownOn` in `app/own-vehicle.ts`, `test_own_off.mts`).
- For whom the tracks are loaded, and for whom not, is tested on the page's own parts (`test_own_rails.mts`).
- Vehicles are known where the map asks for them: from zoom 14 on, and at any zoom those of an open journey. While one is followed the others stay on the map.
- Somebody who goes in a vehicle looks at where they are: what the map asks for then is answered on the device, where the timetable is open in the browser.
- The followed ride goes by the place of its vehicle. What the engine answered is kept beside it (`answered` in `said.ts`): the engine is asked with that, and it holds again once the place makes no times any more.
- **Where they were counts no more** once the permission is denied or has to be asked for again, abroad, and as a simulated ride begins or ends (`onForgotten` in `app/geo-core.ts`, `test_own_forgotten.mts`). No other fix is waited for.
  The last place and the map kept round it go too. What has come of a ride (been on, missed, got off) has no place in it and stays with the open journey, so that nobody is told to get off a ride they have left. That of a simulated one goes.
- "Get off now" is in the header, said aloud, and buzzes where the browser can (not on an iPhone). With another app in front it is a notification, if those were allowed for the site. Said too early, it goes from both, and comes again with a new word.
- **The tracks** come once they are found to be in a train, tram or funicular (nobody else loads them), for the whole country in one file of 1.3 MB with how fast trains may go there (`rails-…/all.bin`, kept by the service worker): the tiles that the map loads for a place somebody looks at would tell the server where they are. With data saver on, or without a network, it goes without.
  The lines worker lays the hops on them (`app/own-rails.ts`, `app/rail-desk.ts`), and from then on the map loads no tile of them.
- **A locked phone** puts the page to sleep: no fixes, no timers. The page keeps the screen on while a journey is followed, and says that it has to stay open. It promises nothing beyond that.
- **Steps** are counted near their stop only, in what the browser tells of the phone's motion while the page is open (`src/motion.ts`, on and off in `app/own-ride.ts`). It is never asked for: Safari hands it out only where they
  allowed it for something else, such as the indoor view. Without it, who has got off is known by the fixes. A browser says nothing of the height.

## On Android

- On in every build but one with `-PsantiagoOwnVehicle=false` (`OwnSwitch`). There no rule is asked, nothing booked, and the fixes come as often as ever.
- One `OwnVehicle` for the app (`Follow.own`) takes every fix the app has anyway: on screen, and from the foreground service of a followed journey behind other apps or with the phone locked. It asks for no permission.
- The map tells it of the vehicles it draws. With the map out of sight `Follow` asks the engine in the app for those around, never the server.
- Trains and trams are measured along the surveyed tracks they are drawn on (`map/RailWays.kt`). Those are looked up off the main thread. Without the survey the engine's ways are told at once.
- The followed trip goes by the place of its vehicle. The journey that is kept and asked about keeps the engine's times, so nothing worked out from a position is sent. The details of a followed journey show the engine's times.
- "Get off now" is booked as an exact alarm for the time the vehicle is expected, and moved as that changes. If it stands at their stop earlier, the notice comes at once and the alarm goes. Both share one claim, so it
  comes once. Without the service (location refused behind other apps) the alarm stays at the last time known. Without the right to exact alarms Android may deliver it late.
- A ride has two alerts, each with an alarm of its own: "Next: …" two minutes before the stop, and "Get off now" some 8 s before the vehicle is there. Each comes once, whether the app or its alarm says it. "Vibrate before your stop" is for both. Without the vehicle (`-PsantiagoOwnVehicle=false`) there is the first alone.
- A permission taken back ends the app's process, and the tracker with it. What is kept of the trip has no place in it.
- Steps are counted near their stop only: the accelerometer goes to the rules (`motion`), with the height by the barometer (`OwnSteps`).
- Every phone the app runs on has the rules, those with 32 bits too. In a build made without their library all is as without it.
- The [3D terrain](map-terrain.md) draws the vehicle and the dot by the same place as the map, and tells of the vehicles around while it is open (`TerrainVehicles`).

## Still open

- The parity with the iPhone is measured on made-up rides. No real ride has been made with the website or Android.
- Without a followed journey a vehicle that no fix has confirmed is kept for half an hour, with one for an hour.
- Words for the settings: "Vibrate before your stop" says nothing yet of the second notice, nor that the page has to stay open.
