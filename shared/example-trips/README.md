# Example trips

38 trips that the website, the iPhone app and the Android app must show the same way. Each app has a test that opens every one of them and compares what it shows with
what is written here, so a change in one app that is not made in the others is noticed at once. No server and no timetable of today is needed: the engine's answers are
stored, and the time is fixed in each example.

| App | Test |
| --- | --- |
| Website | `apps/web/tests/test_example_trips.mts`, part of `npm test` |
| Android | `apps/android/app/src/test/kotlin/app/omniroute/santiago/examples/` (`./gradlew :app:testDebugUnitTest --tests '*ExampleTripsTest'`) |
| iPhone | `apps/ios/SantiagoTests/ExampleTripsTests.swift` (on a Mac: `apps/ios/scripts/test-logic.sh --filter ExampleTripsTests`) |

## What is in a folder

- `example.json`: `about` in a sentence, `now` (Swiss time), `from`, `to`, `via`, `leave` or `arrive`, `settings`; `live` and `later`: made-up delays, cancellations and other
  platforms, and what is heard later while the trip is open; `engine: "old"`: a server that does not choose, so each app does it itself; `open`: which trip is
  opened (else the best one). `shows`: **what every app must show**. `differs`: where one app is known to show something else. `own`: what only one app says.
- `question-n.bin`, `answer-n.bin`, `news-n.bin`: what the app asks (`PlanRequest`), the engine's answer (`PlanResponse`) and its later news of a train (`Trip`), in the engine's own
  format. `fresh-1.bin`: what every trip of the answers says after that news (`RefreshResponse`, without the trains: they are the news). `refused.json`: the engine finds no way. These are made, not written.

`made.json` lists the examples. `known-differences.json` lists the differences between the apps that are known, each with which app is right. A single difference stands in
the example (`differs`: which app, `at` which place in `shows`, what it shows; `null`: nothing). One that is the same everywhere stands there as `always`: `null` means the
app leaves it out, `"*"` that it shows something of its own there (what exactly stands in each example's `own`), else its words for the others' words.

## When a test fails

It prints `place: what must be shown | what is shown`.

"Shows what nobody reads" means that there is a text on the screen that the test does not know: have it read, or name it as not compared.

- **You didn't mean to change it**: it is a bug.
- **You meant to**: change the other two apps too, then write the new text into `shows` (`npm run examples -- accept <example>` does it from the website). Read the difference in git.
- **The other apps can't follow yet**: add the difference to `known-differences.json` and to `differs`. A difference that is gone fails the test as well, so take it out then.

What only Android says (`own`) is written down from its test with `npm run examples -- own <example>`; what only the iPhone app says is written by hand.

Never change `shows` only so that a test passes.

## When the engine or its schema changes

`npm run examples -- make` starts the engine, asks every question again, stores the answers and prints what changed. It needs an engine and its data
(`--engine "path/to/kante serve --data path"`, or `KANTE_EXAMPLES`); the first lines of `tools/example-trips/make.mts` have the details. The timetable must have the
examples' days (January to March 2027).

## What is not compared

Prices, live guidance, the map, the walks through a station's 3D model, and what only "Less outside" adds. Of an opened trip: the buttons, the directions of a walk
one by one, the stops on the way (only how many), the card of where to stand, and the other ways to do a ride. The apps are read in English.
What is heard `later` is read before a new way to another platform is known: the tests have nobody who could work it out.
The engine does not plan with extra trains, so `extra-train` shows the trips without it.
