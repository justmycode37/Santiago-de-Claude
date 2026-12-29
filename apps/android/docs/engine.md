# The engine in the app

The team's engine (Kante) also runs in the Android app: the server's own answering code (`engine/rust/crates/answer`), compiled for the phone, as in the
[iPhone app](../../ios/docs/engine.md) and the [browser](../../../engine/client/README.md). It answers from those parts of the timetable and the map that a
question needs, which it loads from the server. Where the server has no such files (`client/release.json` is not there), the app asks it everything, and
looks for them again every 30 minutes at most.

| | |
|---|---|
| `tools/build-engine.sh` | Builds the library, for `arm64-v8a`, `armeabi-v7a` and `x86_64` (`engine/<abi>/`, not in git) |
| `app/src/main/cpp/kante_engine_jni.cpp` | The way in, over the interface that the iPhone app uses too (`apps/ios/KanteEngine/include/kante_engine.h`) |
| `kante/EngineLibrary.kt` | The library in Kotlin |
| `kante/LocalEngine.kt` | Does what the engine's session says: asks the server for files, keeps them, hands on the answers |
| `kante/EngineSides.kt` | Runs the requests and timers chosen by Rust |
| `kante/OwnEngine.kt` | On which phones, with which files and from where |
| `kante/EngineInFront.kt` | When it is open |
| `live/EngineReady.kt` | What it gets ready for, and the note that there is no server |

Planning is in the shared library, and so is what goes on round it, the same in every app: what to load and when, how old the live data may be, when to
start again, when to rest ([the session](../../../engine/client/README.md)). The Kotlin beside it is what has to do with the phone: files, network,
memory, the time in front, and the race with the server.

## Building it

```bash
apps/android/tools/build-engine.sh             # all three; or name one: arm64-v8a, armeabi-v7a, x86_64
```

About a minute for each. Do it again after a change to `engine/rust`. A release requires all three libraries by default.
For one ABI, build its library and pass e.g. `-PsantiagoAbi=arm64-v8a` to Gradle. A missing library stops the release.

Debug builds warn for each missing ABI and still run. This includes `x86`, which is debug-only.
Without the library the server plans trips, prices are unavailable and the camera cannot identify stops or departures.

## Who answers

[The shared rule](../../../engine/client/README.md#who-answers) decides when to use each engine.
Kotlin handles the requests, timers and cancellation. The app announces when it falls back to the timetable.
In the background a trip from a public station search can use the server. For a private trip,
the [local session](../../../engine/client/README.md#who-answers) reopens only for the ride refresh.

## Memory, data, battery

- Runs on every supported phone (Android 8.0+, including 2 GB, low-RAM and 32-bit `armeabi-v7a` devices), opening whenever 150 MB are free beyond the
  point where Android begins to end apps (250 MB for a timetable that is not unpacked yet: that takes 178 MB for a moment). On low-RAM devices or phones below 3.5 GB it uses 1 worker thread and a 75,000-way cap; below 5.3 GB 150,000
  ways; at 5.3 GB and above the engine default (300,000 ways).
- Open while the app is in front: starts right after the first frame (at most 250 ms after `onStart`), or at once when somebody asks without a server;
  closed 5 s after leaving the screen (or immediately on background `onTrimMemory`).
- 5 s after the last question it gives back what it can, and after a minute without one everything: it sleeps, and opens again (in under a second) with the
  next question, or when a trip is being chosen. On `TRIM_MEMORY_RUNNING_LOW` (and every 10 s while open if free memory drops below 80 MB above Android's
  threshold) it gives back what it can; on `TRIM_MEMORY_RUNNING_CRITICAL` it closes immediately.
- When the app ended twice within a week with the engine open on the screen, and not because somebody ended it (Android says why, from version 11 on), it
  stays off for the rest of the week, or until the next build.
- The timetable is loaded once for each release (14 MB) and unpacked beside it (~100 MB, read where it lies, so it takes no memory of the app), followed by
  the footpath files and line shapes in the same order as on the iPhone; a new trip takes 3 to 4 MB of map. With less than 200 MB of storage free it is not
  loaded. All of it is in `cache/Kante/<server>/`, which Android may empty. With Data Saver on a metered network nothing is loaded; switching to an
  unmetered network or turning Data Saver off wakes it automatically.
- Answers cross JNI as a direct `ByteBuffer`, parsed off the UI thread. The library's memory is given back right after, also when nobody waits for the
  answer any more (`askWithin`): do not call `ask` within a time limit of your own.
- Stops picked by where the phone is are answered by this engine only. While the timetable is on its way the board says so and comes by itself;
  without live data it says "Timetable only".

## Checking it

`LocalEngineTest` has a library and a server of its own. With a phone or the simulated one, and a server that has the files:

```bash
cd apps/android && tools/build-engine.sh && ./gradlew :app:installDebug :app:installDebugAndroidTest && cd ../..
node apps/android/tools/engine-answers.mjs https://my-engine.example:8480 100
```

asks both the same (the phone unlocked: the test opens a window, for in the background Android gives it only the slow cores; with two phones connected, name
one at the end) and says where the answers differ, how long they took and how much memory. `adb shell setprop log.tag.Engine DEBUG` and a new start
of the app: `adb logcat -s Engine` then says who answered what.

### Measured

28 December 2026, 100 random questions on days after it for each run, with our own server.

The answers: **all trips, departures and addresses are the same as the server's**. In some runs one search has the same places in another order (searches are
the server's while it answers). Trips too large for the phone are left to the server, and those whose live data changed in between are not compared.

**A real phone** (Pixel 6 Pro, Android 17, app in front), in turn with the version before, whose rules were still written in Kotlin:

| Median (90 % below) | App | App, before | Server |
|---|---|---|---|
| Trip | 663 and 799 ms (1.87 to 1.94 s) | 753 and 786 ms (1.92 to 1.96 s) | 89 to 110 ms (210 to 320) |
| Way on foot | 130 ms | the same | |
| Departures | 38 ms | the same | |

| Memory of the app (without a map on the screen) | |
|---|---|
| While it works out a question | 553 to 564 MB, at most 717 MB; before: the same |
| When it has given back what it can | 369 to 410 MB |
| Asleep, a minute after the last question | 263 to 266 MB; before: it did not sleep |
| Closed | 260 to 302 MB |

Before the server head start (30 trips on the same network as the server): **both at once 90 ms** (90 % below 343 ms), the server was first each time; **without
the server 615 ms** (2.1 s).

The first trip after it slept takes 1.3 to 2.7 s. Not measured: the battery, and the whole app with its map on the screen on a real phone.

**The simulated phone** (Android 16, x86_64, 4 GB, on a PC): a trip 219 to 225 ms (509 to 520), at most 573 MB, asleep 268 MB, the first trip after that 0.5
to 1.0 s. The engine opens in 0.5 s the first time after the app was installed or updated, then in 0.1 s. (With the parts of the map there already; loading
them takes about 80 ms more for a trip.)

Without a connection it plans where it has the parts of the map already. A trip to a new place, or an earlier one on another line, needs a file that is not
there, and the app says that the planner cannot be reached.
