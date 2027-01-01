# Tests without a simulator

What becomes of each test that needs an iPhone simulator or an Android emulator. This page is a plan: it goes with the last of them.

State of 1 January 2027: 43 files with 642 functions in `apps/ios/SantiagoTests`, 50 functions in `apps/ios/SantiagoUITests`, and two files in `apps/android/app/src/androidTest` that no check runs.

**Where they go**

- **Mac**: the same test, on macOS, in the app's own process. Nothing of it changes but where it runs.
- **Rust**: what it checks is decided in Rust, or is going to be. It becomes a day of the [traveller](../engine/rust/crates/client/src/traveller/mod.rs) or arithmetic in `crates/map`. The app keeps one test that it passes on what Rust says.
- **Pressed**: the page is opened in the test's own process and its button is pressed by its VoiceOver name, as `ShellHostTests` finds the pages today. No finger, so nothing of where a tap lands.
- **Gone**: named under [What is lost](#what-is-lost).

## Tests in the app's process (642)

| File | Functions | First | Then |
|---|---:|---|---|
| LiveSession: another way, offers, the end of a trip | 41 | Mac | Rust: days of the traveller. About 5 stay, for what Swift hands over |
| LiveSession: after the app was ended | 20 | Mac | Rust: `restart` in a day. About 5 stay: the file, and what the page shows |
| LiveSession: the map and the sheet during a trip | 19 | Mac | Rust: arithmetic of camera and sheet. The list of steps (6) stays on the Mac |
| LiveSession: vehicles on the map | 18 | Mac | Rust, with the vehicle feed |
| LiveSession: notices, reminders, widget, Live Activity | 16 | Mac | stays: what is booked with iOS, through the fake notices it has |
| LiveSession: start, stops and pins | 14 | Mac | Rust, with `t3/journeys-in-rust` |
| LiveSession: walks and stations asked for | 7 | Mac | Rust: late answers in a day |
| JourneyStore: what a plan does to the list and the trip | 39 | Mac | Rust, with `t3/journeys-in-rust` |
| JourneyStore: a journey kept and opened again | 29 | Mac | Rust, with `t3/journeys-in-rust` |
| JourneyStore: pages, boards, words | 12 | Mac | stays |
| JourneyStore: walks, stations, fares asked for | 9 | Mac | Rust: late answers in a day |
| JourneyStore: reminders | 6 | Mac | Rust (`reminders.rs` has the rules) |
| MapHost: sleeps, wakes, is made behind a page | 25 | Mac | stays: it is about UIKit's windows and the app's life |
| MapHost: sheet, fit, follow, camera | 16 | Mac | Rust: `insetsChanged` and its moves go to `crates/map`, for many screens, cards and late frames |
| MapHost: signs, names, shapes | 14 | Mac | Rust as far as `names.rs` decides |
| MapHost: VoiceOver and credit | 6 | Mac | stays |
| MapHost: fingers | 5 | Mac | Rust for two taps (`touch.rs`); held pins stay |
| NowStore | 41 | Mac | Rust (`now.rs`), once the store's asking is there |
| SearchStore | 35 | Mac | Rust, with `t3/search-in-rust` |
| ShellHost | 32 | Mac | stays |
| NearbyDepartures | 25 | Mac | Rust (`board.rs`), once the store's asking is there |
| Row | 21 | Mac | stays: measures views. Sizes may differ a little on a Mac |
| VehicleLayer | 15 | Mac | Rust as far as `vehicle_map.rs` decides |
| Events 14, LastWayStore 13, LanguageLookup 12, RailFade 11, OutsideViews 11 | 61 | Mac | stays |
| Location 10, RideRecorder 10, MenuSwipe 10, Tour 7, Kante 7 | 44 | Mac | stays |
| OutdoorsDetour 6, IndoorNavigator 6, OutdoorsPlaceActions 4, MapReturn 4, MapSteps 4, CameraPicture 4, OperatorTexts 4, PageBehind 4 | 36 | Mac | stays |
| AppRouter, Acknowledgement, StationMemory, PictureMarks, MapOverlay, LevelListener (3 each) | 18 | Mac | stays |
| Station3DStore, SheetHeight, MapLevels, HapticsPlay, GivesBack, CoachOrder (2 each), Station3DCard, ReminderCenter, Palette (1 each) | 15 | Mac | stays |
| FirstUnlockFiles | 3 | Gone | `FirstUnlock`'s own logic is tested on the Mac. What iOS answers for a locked file no simulator showed either |

## Robots that tap (50)

| File | Functions | Becomes |
|---|---:|---|
| Tour | 8 | Pressed: 6 (first start, through all of it, home, message, look, names). Gone: stopping the film, a link on the very first start |
| Audit | 6 | Pressed: every page's names, from the same 53 scenes, without opening the app 53 times |
| NowSwipe | 6 | Covered: `NowModelTests` (what comes of which swipe, which movement is the card's), `NowStoreTests` (bin, pin, undo), `MenuSwipeTests`. Gone: that iOS gives the card the finger |
| SearchRow | 5 | Pressed: name, grey line and star, each with what it plans. Gone: that "Departures" and its row do not overlap |
| SheetPull | 5 | Mac: where the list stands (`LiveSession`: the step under way, its first line) and that it stays where they read. Gone: a real pull and a slow finger on a train |
| HapticTouch | 4 | Covered: `HapticTests` (once for each touch). Rust: two taps. Gone: that the real sheet is felt once |
| Pages | 4 | Covered: `ShellHostTests` (which page is there). Mac: a page is as it was left. Gone: upright when turned, slow finger on a shelf |
| OpenPlace | 2 | Rust: the pin stands above its card, for many screens, cards and late frames |
| SavePlace | 2 | Pressed: the star, and the place still there after a start |
| Timetable | 2 | Pressed: a picked place is planned, the arrow goes back. Gone: the swipe back |
| WidgetLook | 2 | Gone in part: `OutsideViewsTests` draws the same views in the app. That iOS draws them in the extension is lost |
| LiveActivityLook | 1 | Gone in part: the same |
| CardSwipe | 1 | Gone: the swipe back in a card |
| SkiDay | 1 | Pressed, in two steps: search to area, area to ski day |
| Photo | 1 | Gone: see `HeldBlur` below. `ShellHostTests` has two tests of the same blur |

## Android

No check uses an emulator but the job that makes pictures.

| What | Proposal |
|---|---|
| `MapEngineTest` (2): the map draws and follows a finger, and comes back after the app was away | Gone. Rust tests the picture and the finger. Lost: that a new surface gets the map again. No check ran it until now |
| `EngineAnswersTest` (1) | Stays as what it is: a measurement on a real phone (`tools/engine-answers.mjs`), not a test. Its manual says "phone or emulator": only the phone is left |
| `tools/perf`, `tools/BUILD.md` | Stay: they measure and make the start profile. They test nothing |

## What is lost

What only iOS itself does, what would go wrong unnoticed, and the cheapest other way to notice it.

| What | Unnoticed | Cheapest other way |
|---|---|---|
| To which of button, list, sheet and card iOS gives a finger | A scroll opens a journey; a sheet or card does not go; "Departures" opens the trip | Two minutes by hand with each TestFlight build, by a list of eight movements. Which movement counts is tested as arithmetic |
| Widgets, Lock Screen and Dynamic Island are drawn in an extension | A card is empty. It happened once: a running clock without a width of its own | A check of the source that each running clock has a width, and one look at the pictures job before a release |
| UIKit ends the app when a held blur is let go (`HeldBlur`) | The app ends when satellite is switched on | `ShellHostTests` on the Mac for the rule; TestFlight's crash reports for iOS itself |
| VoiceOver reads and moves on a real phone | An order nobody can follow. Names and their order are tested | By hand before a release |
| A link opens the app, the turned iPhone, the system's questions | A link opens nothing; the app turns | `Info.plist` can be read by a test on the Mac. The rest by hand |
| A new iOS behaves differently from macOS | Any of the above, after an update | The same list by hand with each new iOS |
| Metal on an iPhone | A 3D shader is missing or slow | `scripts/shaders/check.sh` stays; on a real phone by hand |

The app must still be compiled for iOS in every check. Today only the simulator's build does that. A job that compiles and runs nothing takes its place.
