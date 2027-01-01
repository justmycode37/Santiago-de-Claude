# Tests without a simulator

What becomes of each test that needs an iPhone simulator or an Android emulator. This page is a plan: it goes with the last of them.

State of 1 January 2027: 43 files with 641 functions in `apps/ios/SantiagoTests` (and one that is compiled out and never ran), 50 functions in `apps/ios/SantiagoUITests`, and two files in `apps/android/app/src/androidTest` that no check runs.

**Where they go**

- **Mac**: on the way only. The app is built for macOS (Mac Catalyst) and the same test runs in it, without a simulator.
- **Rust**: what it checks is decided in Rust, or is going to be. It becomes a day of the [traveller](../engine/rust/crates/client/src/traveller/mod.rs) or arithmetic in `crates/map`, and many become one.
- **No app**: it uses no view. It runs in the Swift package, as the logic tests do, or goes where one there says the same.
- **Pressed**: the page is opened in the test's own process and its button is pressed by its VoiceOver name, as `ShellHostTests` finds the pages today. No finger, so nothing of where a tap lands.
- **Gone**: named under [What is lost](#what-is-lost).

**How many need the app**

At most 196 of the 641 use a window, a view or the map, and about half of those check arithmetic. 100 are to be left in the app. A check holds their number: it may fall, and a test added to the app has to replace another. The numbers of the last column are a plan, set by reading names and by what the code uses; each is settled as its file is taken up.

**On a Mac today**

630 of the 641 pass there, in 7 minutes on our own Mac; 592 did unchanged. 35 had failed because a Mac that was never asked for the position says it is inexact: the tests now say it is exact. Two had taken a moment or a screen's size for granted. `aFlightIsLetFinish` failed once on GitHub's Mac and not on ours; why is not known. The app has to be able to open a window, so somebody has to be logged in on that Mac. Eleven cannot be shown on a Mac:

| What | Tests | Becomes |
|---|---:|---|
| Sizes of text and rows (`Row` 7, `ShellHost` 1) | 8 | Text has other sizes there. Lost until `Row` is one test that compares a row with its own text |
| A card in a sheet over the whole app (`ShellHost`) | 2 | A sheet does not get the app's stores there, and the app ends. The card is opened without its sheet |
| What is seen behind a card's head (`ShellHost`) | 1 | Lost: macOS draws that edge in another way |

## Tests in the app's process (641)

| File | Functions | Becomes | In the app in the end |
|---|---:|---|---:|
| LiveSession: another way, offers, the end of a trip | 41 | Rust: days of the traveller | 1 |
| LiveSession: after the app was ended | 20 | Rust: `restart` in a day | 1 |
| LiveSession: the map and the sheet during a trip | 19 | Rust: arithmetic of camera and sheet. What the list of steps shows stays | 7 |
| LiveSession: vehicles on the map | 18 | Rust, with the vehicle feed | 1 |
| LiveSession: notices, reminders, widget, Live Activity | 16 | Rust decides what is booked; what is handed to iOS stays, with its fake notices | 2 |
| LiveSession: start, stops and pins | 14 | Rust, with `t3/journeys-in-rust` | – |
| LiveSession: walks and stations asked for | 7 | Rust: late answers in a day | – |
| JourneyStore | 94 | Rust: `t3/journeys-in-rust`, late answers in a day, `reminders.rs` | 4 |
| MapHost: sleeps, wakes, is made behind a page | 25 | Stays, many of them one test: it is about UIKit's windows and the app's life | 12 |
| MapHost: sheet, fit, follow, camera | 16 | Rust: `insetsChanged` and its moves go to `crates/map`, for many screens, cards and late frames | 3 |
| MapHost: signs, names, shapes | 14 | Rust: `names.rs` | 2 |
| MapHost: VoiceOver and credit | 6 | Stays | 6 |
| MapHost: fingers | 5 | Rust for two taps (`touch.rs`). Held pins stay | 2 |
| NowStore | 41 | Rust (`now.rs`), once the store's asking is there | – |
| SearchStore | 35 | Rust, with `t3/search-in-rust` | – |
| ShellHost | 32 | Stays as far as it is about pages, sheets and VoiceOver. Who may move the map goes to Rust | 18 |
| NearbyDepartures | 25 | Rust (`board.rs`), once the store's asking is there | 2 |
| Row | 21 | Stays as one test over all rows: nothing is cut, in a few languages and sizes | 8 |
| VehicleLayer | 15 | Rust: `vehicle_map.rs` | 3 |
| RailFade 11, MenuSwipe 10 | 21 | Arithmetic of swipes and fading goes to Rust. What is drawn stays | 7 |
| Events 14, LastWayStore 13, Kante 7, OutdoorsDetour 6 | 40 | Rust or no app: dates, filters, the last way home, settings, detours | – |
| LanguageLookup 12, Location 10, RideRecorder 10 | 32 | No app: files and iOS's answers through the fakes they have | – |
| OutsideViews 11, Tour 7, IndoorNavigator 6, MapSteps 4, CameraPicture 4, PageBehind 4 | 36 | The views stay, the rest needs no app | 13 |
| PictureMarks, StationMemory (3 each), Station3DStore, GivesBack (2 each) | 10 | Stay | 8 |
| OutdoorsPlaceActions, MapReturn, OperatorTexts (4 each), AppRouter, Acknowledgement, MapOverlay, LevelListener (3 each), SheetHeight, MapLevels, HapticsPlay, CoachOrder (2 each), Station3DCard, ReminderCenter, Palette (1 each) | 35 | No app | – |
| FirstUnlockFiles | 3 | Gone: `FirstUnlock`'s own logic is tested without the app. What iOS answers for a locked file no simulator showed either | – |
| **Together** | **641** | | **100** |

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

## In which order

1. **The simulator goes.** The robots, their jobs and scripts are removed, and the nightly run with them. The pages are pressed in the app's process instead. What needs the app runs on macOS; what uses no view leaves it where the Swift package can hold it. A check holds the number that is left, and one job compiles the app for iOS.
2. **Map and sheet.** Camera, sheet, signs and two taps become arithmetic in `crates/map`. The pin above its card is tested for many screens, cards and late frames.
3. **Trips.** Following, another way, restarts and late answers become days of the traveller.
4. **Journeys, search, departures**, each with the branch that moves it to Rust.
