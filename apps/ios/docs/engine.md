# The engine in the app

The team's engine (Kante) also runs in the app: the server's own answering code (`engine/rust/crates/answer`), compiled for the iPhone. It answers from
those parts of the timetable and the map that a question needs. The web app does the same in the browser
([`engine/client/README.md`](../../../engine/client/README.md), which also says what the files are and how a server offers them).

| | |
|---|---|
| `KanteEngine/` | The library as a Swift package: `include/kante_engine.h` is its interface (`engine/rust/crates/client/src/ffi.rs`) |
| `Santiago/Kante/EngineLibrary.swift` | The library in Swift, and where its files are kept (`Caches/Kante`) |
| `Santiago/Kante/LocalEngine.swift` | Does what the engine's session says: asks the server for files, keeps them, hands on the answers |
| `Santiago/Kante/EngineSides.swift` | Who answers: the app or the server |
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

As [everywhere](../../../engine/client/README.md#who-answers): the app and the server are asked at the same time, and the first good answer counts.

- A place search and a trip through several places go to the server; the app answers them when there is none, and a search also when the server has not
  answered after 0.7 s: somebody is typing.
- When the server does not answer, the app does, and for the next 30 s it is asked first, or until the server or the connection is there again. Without live data that is by the timetable, and
  the app says so; a ride whose delay is known keeps it (`liveTrip`).
- Vehicles on the map, formations and the coach marks of a platform are the server's alone.

## Memory, data, battery

- It is open while the app is in front: opened 3 s after the start, closed in the background.
- What it unpacks of the timetable is in files (`base.kept`, 104 MB, in `Caches/Kante`; checked as a whole before each use) that iOS reads as they are needed, which does not count as memory
  of the app. 5 s after the last question it gives back what it can, and after a minute without one everything: it sleeps, and opens again with the next
  question, or when a trip is being chosen. How much it takes: [`engine/client/README.md`](../../../engine/client/README.md#memory).
- When iOS says that memory is short, it gives back what it can; when iOS says so again within a minute, it closes until the app comes to the front again.
- Which phones (`EngineRoom`): with 6 GB of memory or more as much of the map as in the browser; with 4 GB (iPhone 11 to 13, SE 3) half of that;
  with 3 GB (SE 2) the server answers everything. It also waits while iOS leaves the app less than 450 MB.
- When the app ended twice within a week with the engine open on the screen, it stays off for the rest of the week, or until the next build (`EngineEnds`).
- The timetable is loaded once for each release (14 MB), a new trip takes 3 to 4 MB of map. In Low Data Mode nothing is loaded, unless it is there already.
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
