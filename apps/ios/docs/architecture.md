# How the native app is built

Santiago for iOS 26 uses SwiftUI, ARKit, Vision, Core ML, ActivityKit and WidgetKit.
The [shared Rust client](engine.md) runs on the phone. Swift adapts its results to Apple APIs and manages
storage, device sensors, file downloads and UI lifecycles. The web and Android apps use the same client.

## Parts

| Folder | What it holds |
|---|---|
| `Santiago/App` | Entry point, `AppModel`, the frame (`Shell/`: pages, tabs, strip, side menu, [layout.md](layout.md)), `DebugScene` |
| `Santiago/Design` | Palette, Liquid Glass controls, rows, headers: every screen is made of these |
| `Santiago/Core` | Settings, location, clock, places, networking and disk cache shared by features |
| `Santiago/Kante` | The engine: its client (`Generated/` comes from `engine/proto`) and [the engine in the app](engine.md) |
| `Santiago/Map` | The map: the host of [the engine all apps share](../../../docs/map-engine.md), its model, the layer protocol, the base layers |
| `Santiago/<Feature>` | `Model/` (pure logic, `nonisolated`, no UI, tested), a store (`@Observable`), screens, its map layers |
| `SantiagoTests` | Swift Testing and XCTest: the logic, and what needs the app itself |
| `docs` | A page per feature, with what is not ported and why |

Rules:

- **State** lives in `@Observable` stores put into the environment in `SantiagoApp`. Views stay small and hold no logic
  worth testing; that goes into `Model/`.
- **Concurrency**: main actor by default (`SWIFT_DEFAULT_ACTOR_ISOLATION`). Parsing, geometry and search over big data run
  off the main actor in `nonisolated` functions or an `actor`. Cancel work whose answer nobody waits for. No timers that
  run while the app is in the background or their screen is away.
- **Data** the web app ships (stations, places, ski and bike areas, stops) comes from the deployed site
  (`https://justmycode37.github.io/Santiago-de-Claude/`) on demand, through the shared disk cache; what is needed at the
  first start or offline is in `Resources/Data/`, made by a script in `apps/ios/scripts/`. Everything from outside is
  untrusted: sizes, numbers and URLs are checked before use, and a failure is said in the screen, with a way to try again.
- **What is kept on the device** cannot be read between a restart of the iPhone and its first unlock, and iOS may start the app in that time
  (Live Activity, a widget's button, location). `UserDefaults` then says "nothing there", and who believes it writes over the real data.
  So whatever reads or writes it is made in `AppParts` or below the content (`App/BeforeUnlock.swift`), which exist only once it can be read (`WhenUnlocked`,
  `FirstUnlock`); never in a `static`, a property of `SantiagoApp`, an intent or a button of the Live Activity. Those wait with `ready()`, or do without.
  Extensions, and values shared with them, go through `OutsideStore`, which reads and writes nothing until then.
  A store writes only after a change, never because it found nothing. What is there but cannot be read is not empty: read the entries one by one
  and put the old data aside before writing (`Stored`, `SportRecorder`).
- **Dependencies**: Apple's frameworks and SwiftProtobuf. Ask before adding another.
- **Time** is Swiss wall time (`SwissTime`), whatever the phone's zone.

## The position and the battery

`LocationService` asks for as little as is wanted right now (`Core/Model/LocationPlan.swift`, tested): the best fix while the map follows, a
journey, a search, AR or a 3D station is on show, or something is measured (`AppModel.locationNeeds`; the ski and bike add-ons only while the map shows you in one of their areas, or your speed is measured); else about
100 m, and only every 25 m. It starts with the best one until a good fix has come (or half a minute has passed). Out of sight nothing is asked
for unless a journey is followed ([live.md](live.md)) or a day on skis or a bike is measured ([outdoors.md](outdoors.md); on board of a followed journey as the ride needs it), and the compass runs only while the map, AR or a 3D station shows it. A feature that needs
more says so with `location.want(_:for:)`; one that needs every fix, also in the background, uses `location.listen(_:_:)` (SwiftUI's `onChange` is
silent there); a page that plans from "here" `location.keepFixGood(for:)` while it is on show, which asks for the exact
position once a minute until a fix has come (`Core/Model/StillHere.swift`, tested), as a phone that lies still sends none by itself. With the permission gone (or "Allow Once" run out) the last place is forgotten, also the one the map
opens at.

## The look

The app should feel as if Apple had made it: the map is the app, and glass floats over it.

- **Liquid Glass is for controls and navigation** (map buttons, bars, the sheet, floating chips), never for content
  rows. Use the system's own first: `.buttonStyle(.glass)` / `.glassProminent`, toolbars, `GlassEffectContainer` for groups
  that sit together, `glassEffect(_:in:)` for a custom shape. No glass on glass, no custom blur or shadow under it. The
  sheet has no background of its own at partial height, so it is glass; at full height the system makes it opaque.
- **Structure**: three pages, one of them the map with a sheet while something is in it, each with a `NavigationStack`, full-screen covers only for the AR
  camera, 3D stations and the tour. Settings is a sheet of its own. A pushed card has its title and a round close button
  (`SheetHeader`); swipe back works everywhere.
- **Type**: the system's text styles with Dynamic Type, up to the accessibility sizes (layouts turn vertical with
  `ViewThatFits` / `AnyLayout`, nothing is cut). Numbers that change use `.monospacedDigit()` and `.contentTransition(.numericText())`.
- **Look**: [design.md](design.md). One accent, greys, plain SF Symbols; colours only from `Palette`, lines in their own.
- **Symbols**: SF Symbols, hierarchical where it helps, `.symbolEffect` for state changes.
- **Rows** are lists: inset grouped in Settings, plain in the sheet, 44 pt targets, swipe actions and context menus for
  what the web has as small buttons (forget, star, set as home).
- **Motion** is the system's springs, short, and gives way to Reduce Motion.
- **Haptics** say what a touch has changed, by its meaning: `.haptic(.select, trigger: x)`, `Haptics.play(.success)`
  ([design.md](design.md#haptics)). Never `sensoryFeedback` or a feedback generator directly: `SourcesTests` finds them.
- **Words** are the web app's: plain English, sentence case, no jargon, and errors that say what to do next. Every string is
  localizable: see [The app's language](#the-apps-language).
- **Accessibility**: labels for icons, values for sliders, combined rows, announcements for get-off / missed / off-route.

## The app's language

The language is chosen in the app and changes at once, so words never go through the system's own lookup
([settings.md](settings.md)). Every word on the screen is looked up in exactly one place:

- in a view, `Text("…")`, `Button("…")`, `Label("…", systemImage:)` and the other titles that take a literal;
  a modifier that takes a bare string gets `Text("…")`: `.navigationTitle(Text("Settings"))`.
- in a model, `String(localized: "…")` where the `String` is made. **Never return a bare English literal**: SwiftUI only looks up
  literals, and `Text(aString)` shows its string as it is, so the words would stay English in every language and nothing would warn.
  A computed property is best, as it is read again after a change of language; a stored text keeps the old one.
- a fixed set of names (a category, a transport type) may stay a plain key that the view looks up: `Text(LocalizedStringKey(x.name))`
  or `AppText.string(x.name)`. Never do this with a name from data: Markdown in it would be drawn.
- names, numbers and texts that are already looked up are shown with `Text(verbatim: x)`, which says so.
- interpolate values, never build sentences from pieces: `String(localized: "Walk to \(stop)")`. Dates and numbers use `AppText.locale`.

`SourcesTests.stringsAreMadeInTheAppsLanguage` reads the code for a `String` made of English words that are not looked up. Files that
were written before the rule are on its list; whoever works on one takes it off. After a build, `node scripts/build-string-catalog.mjs`
takes new texts into the catalog, `--missing` and `--add` fill in German, French and Italian, and
`scripts/check-strings.mjs` (part of `scripts/test-logic.sh`) checks them: [settings.md](settings.md).

## The map

`MapModel` (`app.map`) is how the rest of the app sees the map: what it shows (`center`, `region`, `zoom` as the web's Web Mercator
zoom, `heading`, `pitch`), and how to move it (`show`, `fit`, `setCamera`), keeping clear of the sheet by itself. Nothing but
`Map/` touches the engine that draws it. A feature draws through a `MapLayer` of its own that adds annotations and overlays and is told
when the map settles or its theme changes. See [map.md](map.md).

## Scenes for pictures

In debug builds `DebugScene` reads `SANTIAGO_SCENE` and takes the app to a screen, so `scripts/dev.sh shot <scene> out.png`
photographs it. Every screen a feature adds gets a scene.

## Working on it

```bash
cd apps/ios
scripts/dev.sh build                 # errors and warnings only; the build must stay free of warnings
scripts/test-logic.sh                # what needs no app; after a change --filter the suites it concerns
scripts/build-engine.sh aarch64-apple-ios-macabi && scripts/test-app.sh   # what needs the app, built for macOS (or: test-app.sh NowStoreTests)
scripts/test-remote.sh logic         # either of them from a computer that is no Mac (or: app, with the Mac's screen unlocked)
scripts/dev.sh shot home /tmp/home.png --dark
scripts/mac-tests.sh                 # before a merge, if you have a Mac: the pushed commit, tested there
```

No test starts a simulator. The app is built for macOS (Mac Catalyst) and its tests run in it, so somebody has to be logged in at that Mac's screen.
Widgets, the Share extension and what only iOS does are not in it: [what no test sees](../../../docs/no-simulator.md). GitHub also compiles the app and
both extensions for the iPhone, and runs nothing of that.

**Few tests may need the app.** `scripts/app-tests.max` holds their number, and a check lets it only fall. A rule is tested in Rust; what is Swift but needs no
view goes into a `Model/` folder and a file with the line `// LOGIC_TEST`. A page is opened in a window of the test and pressed by the names VoiceOver
has for its buttons (`PressedTests`, `AppOnStage`).

**Nobody waits longer than five minutes for the logic tests.** They are dealt out to processes by how long each took the last time, and end with `TIMES`,
which says so when it was longer, and a `SLOW` line for every suite of 20 seconds and more. Such a one is made
faster, or its rule is tested where it is, in Rust: rides that took ten minutes here take half a second there
([own](../../../engine/rust/crates/rules/tests/own/README.md)).

- `SANTIAGO_TEST_PROCESSES`: processes for the logic, else two fewer than the Mac has CPUs; apps for the app's tests, else two.
- `test-app.sh` gives its tests to the app in parts of 190 at most, since one app that runs them all keeps too much memory for a small Mac. Several apps run
  side by side, each with a home folder and settings of its own: a test must not count on being the only one that plays, or is at the front.
- A test never waits for a fixed time where it can wait for what it is about, and one that draws on the map puts it into a window: outside of one the
  engine draws nothing, and the test waits until it gives up.
- On a Mac a sheet over the whole app in a test's window does not get the app's stores, and the app ends. `AppOnStage` shows its page without the sheet.

On a Mac, `mac-tests.sh` runs both. It takes one commit at
a time, fetched from GitHub, and ends with `PASSED`, `FAILED` or `STOPPED` and the reason. `mac-tests.sh status` shows the line.
Queue the combined branch once it is ready. A newer commit replaces its own branch's ticket. Other branches wait their turn.
The worker picks up script updates between jobs.

A class with an `isolated deinit` has `@MainActor` written before it, though that is what it is anyway: with `-O` Swift 6.3.3
forgets it for the tests' module ("deinit is marked isolated, but containing class … is not isolated to an actor").

Why nothing is copied: `git archive` on Windows gives every line CR LF, which Swift reads as one character. A list read line by line was then one
endless line, and the tests took 12.6 GB instead of 0.4 and never ended.

`dev.sh` and `test-app.sh` queue builds and runs between checkouts, so several can work on one Mac. A new file in a source folder is in
the target by itself; `scripts/dev.sh gen` after a change to `project.yml`.

