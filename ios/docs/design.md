# The look

The web app on a phone, made with SwiftUI: the same colours, sizes, words, order and movements. **The web is the specification.** Its CSS pixels are
points here, and where the two differ without a reason written down, this app is wrong. How a screen is laid out over the map: [layout.md](layout.md).

What iOS has and a web page has not stays, and stays quiet: Dynamic Type, VoiceOver, Increase Contrast, Reduce Motion, haptics, widgets, Siri, the Live
Activity, swipe back, context menus. No Liquid Glass where the web has a plain surface.

## Where it comes from

`node ios/scripts/build-web-look.mjs` reads the web's CSS and icons and writes them into `Design/`; run it after they changed there (`--check` only says so).

| File | What is in it | Written by |
|---|---|---|
| `Palette.swift` | the colours by their CSS names (`--bar-secondary` is `barSecondary`), day and night | the script, between its marks; what is no variable in the CSS stands below them |
| `WebLook.swift` | shadows and curves (`WebCurve.spring`) | the script |
| `WebIcons.swift` | the icons, grouped by the file they are from (`WebIcon.Bar.pin`, `WebIcon.K.walk`) | the script |
| `WebStyle.swift` | `.type(18, 700, line: 24)` for `700 18px/24px` (Helvetica Neue in lines of 20 under `\.webFont` `.map`, as the web's cards on the map have it), `.surface(…)` for background, radius and shadow, `.glass(in:)` | by hand |
| `Controls.swift`, `Sheet.swift`, `SettingsControls.swift` | the web's controls; the class of each stands beside it | by hand |
| `BottomSheet.swift`, `Model/SheetPositions.swift` | the sheet: its heights and how it follows a finger, as `src/app/sheet.ts` has them. A finger that begins on a button of it pulls too: the button lets go | by hand |

## Colours

Views take their colours from `Palette` and nothing else. Which one depends on where they stand, as in the CSS:

| Where | Ground | Words | Lines, quiet grounds |
|---|---|---|---|
| in a sheet (`.kj`) | `surface` | `ink`, `ink2`, `ink3` | `line`, `card`, `tonal`, `tonal2` |
| over the map | `barBg` | `barText`, `barSecondary` | `hair`, `pressed` |
| in Settings and on a page (`.set-page`) | `spBg`, `spCard` | `barText`, `barSecondary` | `hair`, `spFill` |

- `userBlue` is behind what is chosen, `accentInk` what can be tapped among words, `brand` (yellow) the one button a sheet is mostly opened for.
- `warn` is a tight change or a platform that changed, `alarm` late, cancelled or closed, each with a ground of its own (`warnBg`, `alarmBg`).
- **Lines** keep the colour they are known by (`LineColors`, [docs/line-colours.md](../../docs/line-colours.md)): it is what stands on the vehicle.
  Without one, long-distance and fast trains are SBB's red, all others grey.
- A colour is never the only sign: a word, an icon or a shape says the same.
- With Increase Contrast quiet words and lines are stronger (`strong`); the web has nothing like it. `PaletteTests` checks that they can be read.
- The names below "The names of before" are on their way out.

**Corners** are parts of a circle, as in CSS: `RoundedRectangle(cornerRadius: 16, style: .circular)`, `Capsule(style: .circular)`. The system’s `.continuous` is for glass and
widgets. Each shape says which (`SourcesTests`).

## Icons

`Icon(WebIcon.Bar.pin, size: 22)`. SF Symbols only for what the web has no icon for, and in what is the system's own (a menu, a widget, the share sheet).
What a search result or a saved place stands for is a `SearchIcon`, which is one of the web's or the symbol somebody chose for a place.

## Controls

| Control | On the web | For |
|---|---|---|
| `Fab` | `.fab` | a round button over the map |
| `.floatChip`, `Toast` | `.float-chip`, `.toast` | "Search this area"; what is said for a moment |
| `.chip(on:)` | `.chip` | a choice in a row of them (`FadingRow`) |
| `.pill`, `.pill(.start)`, `mainButton()` | `.pill-btn`, `.start` | a button in a sheet; the yellow one |
| `PlaceActionStyle` | `.ps-action` | what can be done with a place |
| `.mapCard` | `.pf-go` | a button of a card on the map |
| `RoundButton`, `CloseButton` | `.ps-btn`, `.round-btn` | in the head of a sheet |
| `.row`, `.row(bleed:pressed:)` | `:active` of a row | a row that is a button |
| `.words`, `PressFade` | | words alone, a picture |
| `SheetHeader`, `SheetHeading`, `SheetNote` | `.ps-head`, `.home-head` | the head of a card, of a part of it; nothing found |
| `SetGroup`, `SetRow`, `SetSwitch` … | `.set-…` | Settings |

What is small to look at is 44 pt to touch (`contentShape` with a negative inset). For a `Menu` or a link there is the look alone (`ChipLook`, `PillLook`, `PlaceActionLook`).

## How to build a screen

1. Open it on the web at 402 px and list its states: empty, loading, full, nothing found, no network, day and night, sheet low, half and full.
2. Take sizes, weights, colours and gaps from the CSS, not from a picture. `.kj` and the media queries come after the plain rules.
3. Take the words from `index.html` and `src/`: most are translated already ([settings.md](settings.md)).
4. Keep the logic: `Model/` does not change for a look.
5. Give each state a scene ([architecture.md](architecture.md#scenes-for-pictures)), and lay its picture beside the web's, by day and at night.
6. Look at it with the largest text and with VoiceOver, which the web cannot tell you about.

## Haptics

One touch, one answer: what a finger does is felt, softly and always in the same way, and what the app does by itself is not, but for what
matters on the way (below). Said by its meaning, in `Design/Haptics.swift`; how each feels is in `Design/Model/Haptic.swift`, and only there.

| Meaning | When | Feels like |
|---|---|---|
| `select` | any button, row or chip that says nothing more: another choice or tab, a step, closing, "Show all"; the map turned past north by two fingers | a tick |
| `open` | something opens: a journey, a place, a vehicle, a board, a page, the search, a sheet | a soft tap |
| `snap` | something comes to rest: a sheet the finger let go, the side menu, the map tilted up or laid flat, the map at the traveller's dot after the locate button, a list pulled down and refreshed | a soft bump |
| `toggle(on)` | a switch of our own: star, following a vehicle, reminder, light and dark, torch, first person; following a trip ends (off) | on a light tap, off a fainter one |
| `lift` | a long press takes hold | a firm tap |
| `swap` | from and to change places | a crisp tap |
| `success` | saved, copied, added, removed for good, found by the camera (a sign, a vehicle, a stop) | the system's success |
| `warning` | something is in the way or nothing was found: a message says why | the system's warning |
| `failure` | what was asked for did not work | the system's error |
| `start` | "Start" is tapped | one full tap |
| `next` | the next step of a trip is on | a light, clear tap |
| `getOff` | get off soon | three knocks with a buzz behind each, 1.1 s |
| `arrived` | the trip is over | two quick steps up and a soft end |

Which call:

| Call | For |
|---|---|
| nothing | a button in one of our styles (`.row`, `.chip`, `.words`, `PressFade`, `.pill`, `Fab`, `RoundButton`, `.feltPlain` …): the style answers with `select`, and `AppModel.open` and the sheets with `open` |
| `Haptics.answer(_:)`, `.haptic(_:trigger:)` | whatever can also happen without a finger: felt only while one is on the screen or has just left it (0.7 s), and only as the first answer to that touch |
| `Haptics.play(_:)` | in a button's action, where it means more than `select`; how something ended (`flash`, `say`); the live events of a trip |
| `.haptic(…, always: true)` | a trigger that is news in itself (the camera has found something), or is passed several times under one finger |

- Of all that is asked for in one turn of the main actor only what says most is felt (`HapticGate`): a tapped row that opens a journey is `open`, not `select` too.
  At most one in a tenth of a second: while one is still felt, one that says more waits for its end and any other is left out.
- `TouchWatch` tells of the fingers. One that has gone further than 44 points, or that the list or row under it goes along with, is a swipe, not a tap (`isSwipe`): the buttons in our styles and the switches do nothing then.
  SwiftUI lets a row act wherever on it the finger ends, so that a swipe along it chose it.
  A sheet's height that the app sets, or that changes as a card grows, has no finger and is silent.
- A page without the system's bar goes back by a swipe from the edge only if the first page of its `NavigationStack` has `.swipesBack()`: UIKit ends the gesture with the bar.
- Our styles are for a `Button` only: they wrap its action. A `Menu`, picker or link takes the look alone (`ChipLook`, `PressFadeLook`) or the system's style;
  what opens or is chosen is felt all the same (`AppModel.paths`, `.haptic(_:trigger:)`).
- A chip whose tap is answered a moment later, by what comes of it, has `haptic: nil`.
- Never on scrolling, nor on text being typed.
- Not felt either: a plan made again on coming back or online (`JourneyStore.isAutomatic`), a step reached by walking in the 3D stations, the tour's film.
- The system's own controls are felt by themselves: switches, wheels and calendars, the pull before a refresh, context menus, swipe actions.
  What is chosen in a menu, a segmented control, with a stepper or on the walking speed's slider is ours to say.
- Only while the app is in front (`Haptic.plays(isInFront:)`), but for `getOff`, which is felt under a call or the control centre too.
- Before a finger's movement that may need one, `Haptics.prepare(_:)`.
- Settings › Haptic feedback (`Settings.haptics`) silences all but `getOff`, which has a switch of its own (`Settings.alightBuzz`): who plays it asks that one.
- In the background and on a locked iPhone nothing of this plays, `getOff` neither: the notification is what is felt there, as iOS and the ringer have it.

**A trip under way** (`Live/`):

| Event | Plays |
|---|---|
| the walk's cue changes, a ride begins or ends, a new way after leaving the old one | `next` |
| your stop is next, if `alightBuzz` is on | `getOff` |
| off the route, a platform changes, a change gets tight | `warning` |
| a ride is cancelled or a connection missed | `failure` |
| the trip was planned anew and goes on | `success` |
| the destination is reached | `arrived` |

The simulator has none. `xcrun simctl spawn booted log stream --level debug --predicate 'category == "haptics"'` says what would be felt;
the scenes `haptics` and `haptics:off` play each once. On an iPhone, Testing tools › Haptics plays each by a tap.
