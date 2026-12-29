# The engine in the app

The team's engine (Kante) also runs in the app: the server's own answering code (`engine/rust/crates/answer`), compiled for the iPhone. It answers from
those parts of the timetable and the map that a question needs. The web app does the same in the browser
([`engine/client/README.md`](../../../engine/client/README.md), which also says what the files are and how a server offers them).

| | |
|---|---|
| `KanteEngine/` | The library as a Swift package: `include/kante_engine.h` is its interface (`engine/rust/crates/client/src/ffi.rs`) |
| `Santiago/Kante/EngineLibrary.swift` | The library in Swift, and where its files are kept (`Caches/Kante`) |
| `Santiago/Kante/LocalEngine.swift` | Does what the engine's session says: asks the server for files, keeps them, hands on the answers |
| `Santiago/Kante/EngineSides.swift` | Runs the requests and timers chosen by Rust |
| `Santiago/App/EngineInFront.swift` | When it is open, what it gets ready for, the note that there is no server |

Planning is in the shared library, and so is what goes on round it, the same in every app: what to load and when, how old the live data may be, when to
start again, when to rest ([the session](../../../engine/client/README.md)). The Swift beside it is what has to do with the phone: files, network,
memory, the time in front, and the race with the server.

## Building it

```bash
apps/ios/scripts/build-engine.sh
```

makes `KanteEngine/KanteEngine.xcframework` (not in git; needs [Rust](https://rustup.rs), about two minutes the first time). Do it again after a change to
`engine/rust`. A release requires the library for its destination. Without the library a debug build warns and still runs.
The server plans trips, prices are unavailable and the camera cannot identify stops or departures. The
[rules the apps share](../../../engine/rust/crates/rules/README.md) (`Santiago/Kante/Rules.swift`) live in the library.
With a library from before `kante_rules` the app is not linked: build it again. `mac-tests.sh` builds it first; `dev.sh` and Xcode take what is there.

## Who answers

[The shared rule](../../../engine/client/README.md#who-answers) decides when to use each engine.
Swift handles the requests, timers and cancellation. The app announces when it falls back to the timetable.

## Not ready yet, or not to be had

`EngineWatch` finds out of what the session asks for, and what comes of it, how the engine stands (`EngineStand`); `EngineStanding` holds that for the screens.

- **On its way** (`opening`, `loading` with how much is there): a plan waits for it, up to four minutes, and is made by itself then. Where the
  server did not answer it is asked again three times meanwhile. The cards on Now, the last way home and Explore ask again when it opens (`opened`).
- **Not to be had**: each cause has its words and, where one can do something, a button (`EngineWords`): Low Data Mode, too little storage, closed
  for want of memory, left alone after it ended the app, a form of the files this version does not know, and one for the rest.
- **Where the stairs are** (`EngineWatch.ways`: `waysComing`, `waysHeldBack`, `waysFailed`) comes after the timetable. A plan with few stairs or none that has
  no answer for want of it (`KANTE_NOT_NOW`, code 2 and 3) says so, and is planned again once it is there (`KANTE_PATHS`, `plansAgain`); so are the cards on Now
  and the last way home. A file of a release that came but cannot be written is told as status 507, with what is in it.
- `KANTE_NOT_NOW` with code 1 is "not yet" as well (`KanteError.Reason.notYet`), with code 0 there will be no answer (`private`).
- **An estimated walk** (`Walk.approximate`): "walk estimated" in the list and on the step, only direction and distance instead of turns, and the note
  that it was not checked for stairs where few or none are wanted. It is looked for again as the journey opens and every five minutes. A change's
  time is the timetable's, so nothing is said of it.

## Memory, data, battery

- The app opens the engine 3 s after launch or immediately if a request has no server. In the background it releases the engine.
  A [private ride refresh](../../../engine/client/README.md#who-answers) can reopen the stored timetable just for that request.
- What it unpacks of the timetable is in files (`base.kept`, 104 MB, in `Caches/Kante`; checked as a whole before each use) that iOS reads as they are needed, which does not count as memory
  of the app. 5 s after the last question it gives back what it can, and after a minute without one everything: it sleeps, and opens again with the next
  question, or when a trip is being chosen. How much it takes: [`engine/client/README.md`](../../../engine/client/README.md#memory).
- When iOS says that memory is short, it gives back what it can; when iOS says so again within a minute, it closes until the app comes to the front again.
- Which phones (`EngineRoom`): with 6 GB of memory or more as much of the map as in the browser; with 4 GB (iPhone 11 to 13, SE 3) half of that;
  with 3 GB (SE 2) the server answers everything. It also waits while iOS leaves the app less than 450 MB.
- When the app ended twice within a week with the engine open on the screen, it stays off for the rest of the week, or until the next build (`EngineEnds`).
- The timetable is loaded once for each release (14 MB; where the stairs are, two more files of 2 MB each), a new trip takes 3 to 4 MB of map. In Low Data Mode only the small files are
  loaded (which release there is, the delays of now); the timetable after a tap on "Load 18 MB", with where the stairs are; these alone after "Load 4 MB". A load that breaks off starts from the beginning.
- It gets ready for a trip from where you are (not on a ride) and to the first place a search finds.

The whole app on an iPhone 16 Pro Max, measured with the scene `engine-bench` (ten trips across the country, a debug build, 28 December 2026):

| | Whole app |
| --- | --- |
| without the engine | 452 to 474 MB, of it the map's graphics 260 to 289 MB |
| after each of the ten trips | 766 to 829 MB (before it unpacked into files and gave back memory: 724 to 904 MB in two runs) |
| at most | 833 MB |
| in a pause | 663 MB |
| engine closed | 470 MB |
| opened again, in 0.1 s | 498 MB |

iOS would have given the app another 2.7 GB. Phones with 4 GB have not been measured. In the simulator, which does not count the graphics, the same
trips took at most 578 MB before and 473 MB now, and 507 and 415 MB in a pause.

`-santiago.engine server` as a launch argument switches it off. The tests of the app run without it; `LocalEngineTests` has a session and a server of its own.
