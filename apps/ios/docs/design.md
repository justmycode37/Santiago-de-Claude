# The look

Santiago's own layout, as the web app has it on a phone, made of what iOS 26 offers: Liquid Glass, system type, SF Symbols, native
sheets and lists. Quiet: content first, few colours, plain symbols. It must not look like Apple Maps: where the two differ, Santiago's
way of doing it wins; where the web app draws something iOS has a control for, the control wins.

The feel is that of the ChatGPT app: little on the screen at once, floating round buttons in place of bars, edges that blur out, thin
outline symbols, one filled button at most.

- **Edges get soft, they do not end.** What scrolls under a header, a field or a button at the bottom gets a little blurred and sinks into the page's colour, so gently that
  nobody notices an effect: `softEdges()` on every scroll view or list, and after it what stays, in a `safeAreaBar(edge:)` (the head of a card in a `cardHead`); never a bar with a background, a divider or
  a hard edge. Over the aerial photos, where the page's colour would be a fog, the photo itself goes on, softer and darker, under white signs. More: [layout.md](layout.md).
- **Space in place of lines.** Rows are held apart by room (at least 52 pt high, 20 pt at the sides); separators only in long lists of the same kind
  (departures, stops), thin and in `line`.
- **Type does the work**: large bold headings, 17 pt text, grey for the second line; no small print under everything, no boxes in boxes.
- **One filled button** on a screen (Start, Directions), a capsule; everything else is plain text or a round button.
- **Movement** is soft and short (`.smooth`, `.snappy`), with a light tap where something is chosen.

## Layout

Portrait only: on its side an iPhone has room for one card over the strip and the tabs, and a sheet covers the map. Landscape would need a layout of its own.

Pages, tabs, strip and side menu: [layout.md](layout.md). What they look like:

- **Now, Map, Explore** on three free symbols at the foot of the screen, over them the strip on glass. Top and foot of the screen are softened.
- **Round glass buttons** at the top, two at most on a side: the side menu at the start, where I am at the end; on the map the layers under it
  (`Map/MapLayersSheet.swift`: Normal, Satellite, 3D, live vehicles, events and places with the groups of places to tick, the piste map), the compass while the map is turned, and at a
  station with several levels the one that is shown ("0", "−2"; [world-levels.md](world-levels.md)).
  With the trip's card open they stand in a column at the end under it and move with its height. Where the sheet leaves too little room the layers give way first, then the compass (`MapButtons`).
- **The map** is swisstopo's in Santiago's own whites and greys ([map.md](map.md)), without shops and offices. Santiago draws stations as small squares and stops as
  small dots with their names, in the accent. Events and places are off until the layers sheet switches them on, as on the web.
- **Over the map** (`Map/MapTopBar.swift`): while journeys or a journey are open the trip's card on glass, as wide and with the same rows as on the timetable page (start, destination, swap, when, via,
  options; `TripEditor` is both); under way the bar with departure, line segments and arrival.
- **The sheet** (`Map/MapSheet.swift`) is there only while something is in it: peek, half and full height (on a small iPhone no half where another height is as good as that); with the trip's card up to just below it
  (`PresentationDetent.below(card:screen:)`, from the card's measured edge), so that the trip and its route stay in sight. It is the system's glass until it is full.
  At its lowest every card has the same small layout, one line in the middle of the glass (`SmallCardPlace`): sign, name, its main button, ✕ (`Map/SmallCard.swift`; a new kind of card gets one there). With the height it fades over
  to the tall one, never both at once (`CardFade`). Pulled down it closes what is in it. What floats at its foot ends above the iPhone's home indicator: the system leaves that room out at some heights, `MapSheet` adds it.
- Headings are large, bold and at the leading edge; a card closes with a round ✕ and goes back with a round ‹ (`chevron.backward`, the one sign for it in the app).

## Colours

All in `Design/Palette.swift`; views use nothing else, but for `.primary`, `.secondary`, `.tertiary` and the system's fills.
`.tertiary` is for what says nothing of its own (the chevron of a row, a mark between two signs): it has 1.7 : 1.

With Increase Contrast on some are stronger (light · dark): the grounds stand out from each other, and what is written on them is darker (at night
lighter) in turn. `PaletteTests` computes that accent, red, orange and small print have 4.5 : 1 on every ground, in all four looks.

| | Light | Dark | Increase Contrast | For |
|---|---|---|---|---|
| `accent`, `accentInk` | Petrol `#176B87` | Petrol `#65B5CE` | `#0F4C61` · `#9AD8EB` | what can be tapped or is chosen, switches, the way and its end on the map, live and open (`live`, `pin`), when to leave on a journey's tile |
| `onAccent` | White | Midnight `#151515` | | text and symbols on the accent |
| `page` | Milk `#F6F6F6` | Midnight `#151515` | `#DEDEDE` · black | behind the cards of a grouped list |
| `card` | White | Charcoal `#212121` | White · `#333333` | a card, a place's disc on the map |
| `tile` | Milk `#F6F6F6` | Charcoal `#212121` | `#DEDEDE` · `#3A3A3A` | a card on `sheet` (Now, a journey in the list) |
| `quiet` | Cloud `#E5E5E5`, 60 % | Iron `#444444`, 55 % | `#D6D6D6` · `#4A4A4A` | behind a field, a chip or a grey button |
| `sheet` | White | Midnight `#151515` | | the pages Now and Explore, the sheet at its full height (lower it is glass) |
| `chosen` | `#EBEBEB` | `#383838` | `#949494` · `#6B6B6B` | the pill of the chosen tab |
| `line` | Cloud `#E5E5E5` | Iron `#444444` | `#767676` · `#8E8E8E` | between rows |
| `ink` | Midnight `#151515` | Milk `#F6F6F6` | | a shape drawn on glass |
| `walk`, `marker` | Iron `#444444` | Cloud `#E5E5E5` | | walks; a place's glyph on the map |
| `small` | `#666666` | `#A0A0A0` | `#444444` · `#C8C8C8` | small print: sources |
| `alert` | red `#D70015` | red `#FF6961` | `#9E0010` · `#FFABA6` | late, cancelled, not possible; nothing else |
| `accentGround`, `alertGround` | `#176B87`, `#D70015` | the same | `#0F4C61`, `#9E0010` · as without | under words the system writes in white: a swipe's button |
| `warn` | orange `#C93400` | orange `#FFB340` | `#8A2400` · `#FFC670` | a tight change, a notice; nothing else |

- **Lines** keep the colour they are known by (`LineColors`, [docs/line-colours.md](../../../docs/line-colours.md)): it is what stands on the vehicle. A
  line without one is petrol.
- A colour is never the only sign: a word, a symbol or a shape says the same.
- Words alone that are a button get `.buttonStyle(.words)`: they are underlined with iOS's Button Shapes on.
- Grouped lists and forms are a `GroupedList`, which has the page, the cards and switches in the accent.
- The web app keeps its own four colours; they are not used here.

## Symbols

- SF Symbols only, in one colour, regular or medium weight, outlined; filled only where a symbol is chosen or stands on the map.
- No tile, disc, gradient or border behind a symbol in a list. The round grey buttons of the saved places are the exception: they
  are buttons. So is the petrol tile at the head of the departure board, which has been there since version 13 and stays.
- What cannot be tapped stands on no disc and in no ring, also at the head of a card: a place's kind is a small symbol in the grey line. The star
  is for saving only, never the sign of a kind of place (sights have binoculars).
- None where the words are enough, and never two beside each other. A line's badge has its number only.
- In front of a row's words: `rowSymbol()` (`Design/Controls.swift`). Its column grows with the letters; at the accessibility sizes it goes and the words have the row (so do the icons of the search, `SearchIconView`). No row gives its symbol a
  width of its own: `RowTests` looks for one.
- A line of parts ("Bus 107 · Bay T") that may need more than one line is a `PartsText`: no dot is left hanging at the end of a line, and what is short at the end of a part stays with the word before
  it (`LineOrder.kept`).
- What has to be there whole is a `wholeText()`: with hyphens the system measures a text otherwise than it draws it, and ends it in "…".
- A choice with a value beside its name is a `ChoicePicker`: at the accessibility sizes the value stands under the name, in full.
- A badge in a line's colour has an outline where that is the page's, and with Increase Contrast wherever it stands out less than 3 : 1 (`BadgeEdge`).

## Glass

Glass is for controls that float over content (the map's buttons, the sheet, bars), never for the content itself, and never tinted but
for the one main button of a screen.
With Increase Contrast on a floating button has an outline (`contrastEdge`): over a ground of its own colour the glass has no edge one could see.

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
| nothing | a button in one of our styles (`.row`, `.chip`, `.words`, `PressFade`, `mainButton`, `RoundGlassButton`, `.feltPlain` …): the style answers with `select`, and `AppModel.open` and the sheets with `open` |
| `Haptics.answer(_:)`, `.haptic(_:trigger:)` | whatever can also happen without a finger: felt only while one is on the screen or has just left it (0.7 s), and only as the first answer to that touch |
| `Haptics.play(_:)` | in a button's action, where it means more than `select`; how something ended (`flash`, `say`); the live events of a trip |
| `.haptic(…, always: true)` | a trigger that is news in itself (the camera has found something), or is passed several times under one finger |

- Of all that is asked for in one turn of the main actor only what says most is felt (`HapticGate`): a tapped row that opens a journey is `open`, not `select` too.
  At most one in a tenth of a second: while one is still felt, one that says more waits for its end and any other is left out.
- `TouchWatch` tells of the fingers. A sheet's height that the app sets, or that changes as a card grows, has no finger and is silent.
- Our styles are for a `Button` only: they wrap its action. A `Menu`, picker or link takes the look alone (`ChipLook`, `PressFadeLook`) or the system's style;
  what opens or is chosen is felt all the same (`AppModel.paths`, `.haptic(_:trigger:)`).
- A chip whose tap is answered a moment later, by what comes of it, has `haptic: nil`.
- Never on scrolling, nor on text being typed.
- Not felt either: a plan made again on coming back or online (`JourneyStore.isAutomatic`), a step reached by walking in the 3D stations. (In the tour the platform, the message to get off and the arrival are.)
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
