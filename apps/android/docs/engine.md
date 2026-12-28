# The engine in the app

The team's engine (Kante) also runs in the Android app: the server's own answering code (`engine/rust/crates/answer`), compiled for the phone, as in the
[iPhone app](../../ios/docs/engine.md) and the [browser](../../../engine/client/README.md). It answers from those parts of the timetable and the map that a
question needs, which it loads from the server. Where the server has no such files (`client/release.json` is not there), the app asks it everything, and
looks for them again every 30 minutes at most.

| | |
|---|---|
| `tools/build-engine.sh` | Builds the library, for `arm64-v8a` and `x86_64` (`engine/<abi>/`, not in git) |
| `app/src/main/cpp/kante_engine_jni.cpp` | The way in, over the interface that the iPhone app uses too (`apps/ios/KanteEngine/include/kante_engine.h`) |
| `kante/EngineLibrary.kt` | The library in Kotlin |
| `kante/LocalEngine.kt` | Loads what is missing, keeps it, fetches the live data; one question after the other |
| `kante/EngineSides.kt` | Who answers: the app or the server |
| `kante/OwnEngine.kt` | On which phones, with which files and from where |
| `kante/EngineInFront.kt` | When it is open |
| `live/EngineReady.kt` | What it gets ready for, and the note that there is no server |

Planning is in the shared library. The Kotlin beside it is what has to do with the phone: files, network, memory, the time in front.

## Building it

```bash
apps/android/tools/build-engine.sh             # both; or name one: arm64-v8a (phones), x86_64 (the simulated phone)
```

About a minute for each. Do it again after a change to `engine/rust`. **Without it the app is built all the same, and asks the server everything**, as
it does on phones of 32 bits.

## Who answers

As on the [iPhone](../../ios/docs/engine.md#who-answers), with the same times: the app first, after 0.9 s for a trip (0.3 s for an address, 0.5 s else) the
server as well, and the first answer counts. Searches and trips through other places are the server's while it answers. Vehicles, formations and shared
links are always the server's.

- When the server does not answer, the app does, by the timetable if there is no live data, and says so once. A ride whose delay is known keeps it
  (`KanteClient.liveTrip`).
- One request for live data that fails does not take the delays away before they are a minute old.
- Time that a question waited for others does not count as "this phone is slow".
- While a trip is followed in the background the engine is closed and the server answers.

## Memory, data, battery

- On phones that say they have 3.5 GB or more (sold with 4 GB), and only when 450 MB are free beyond the point where Android begins to end apps. Below
  5.3 GB a question that needs much of the map goes to the server (150,000 ways, else 300,000).
- Open while the app is in front: 3 s after the start, closed 5 s after it left the screen.
- 5 s after the last question it gives back what it can. Since Android 14 nobody tells an app on the screen that memory is short, so it looks itself every
  10 s: under 150 MB it gives back what it can, and closes if that was not enough.
- When the app ended twice within a week with the engine open on the screen, and not because somebody ended it (Android says why, from version 11 on), it
  stays off for the rest of the week, or until the next build.
- The timetable is loaded once for each release (14 MB) and unpacked beside it (100 MB, read where it lies, so it takes no memory of the app); a new trip
  takes 3 to 4 MB of map. All of it is in `cache/Kante/<server>/`, which Android may empty. With Data Saver on a mobile network nothing is loaded.

## Checking it

`LocalEngineTest` has a library and a server of its own. With a phone or the simulated one, and a server that has the files:

```bash
cd apps/android && tools/build-engine.sh && ./gradlew :app:installDebug :app:installDebugAndroidTest && cd ../..
node apps/android/tools/engine-answers.mjs https://my-engine.example:8480 100
```

asks both the same and says where the answers differ, how long they took and how much memory. `adb shell setprop log.tag.Engine DEBUG` and a new start
of the app: `adb logcat -s Engine` then says who answered what.

RESULTS
