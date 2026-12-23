# The look

Quiet and native: the app should look as if it came with the iPhone. Content first, few colours, plain symbols.

## Colours

All in `Design/Palette.swift`; views use nothing else, but for `.primary`, `.secondary`, `.tertiary` and the system's fills.

| | Light | Dark | For |
|---|---|---|---|
| `accent`, `accentInk` | Petrol `#176B87` | Petrol `#65B5CE` | what can be tapped or is chosen, switches, the way and its end on the map, live and open (`live`, `pin`) |
| `onAccent` | White | Midnight `#151515` | text and symbols on the accent |
| `page` | Milk `#F6F6F6` | Midnight `#151515` | behind the cards of a grouped list |
| `card` | White | Charcoal `#212121` | a card, a place's disc on the map |
| `sheet` | White | Midnight `#151515` | the sheet at its full height (lower it is glass) |
| `line` | Cloud `#E5E5E5` | Iron `#444444` | between rows |
| `walk`, `marker` | Iron `#444444` | Cloud `#E5E5E5` | walks; a place's glyph on the map |
| `alert` | red | red | late, cancelled, not possible; nothing else |
| `warn` | orange | orange | a tight change, a notice; nothing else |

- **Lines** keep the colour they are known by (`LineColors`, [docs/line-colours.md](../../docs/line-colours.md)): it is what stands on the vehicle. A
  line without one is petrol.
- A colour is never the only sign: a word, a symbol or a shape says the same.
- Grouped lists and forms are a `GroupedList`, which has the page, the cards and switches in the accent.
- The web app keeps its own four colours; they are not used here.

## Symbols

- SF Symbols only, in one colour, regular or medium weight, outlined; filled only where a symbol is chosen or stands on the map.
- No tile, disc, gradient or border behind a symbol in a list. The round grey buttons of the saved places are the exception: they
  are buttons.
- None where the words are enough, and never two beside each other. A line's badge has its number only.

## Glass

Glass is for controls that float over content (the map's buttons, the sheet, bars), never for the content itself, and never tinted but
for the one main button of a screen.
