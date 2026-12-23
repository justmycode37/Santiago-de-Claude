# The look

Quiet and native: the app should look as if it came with the iPhone. Content first, few colours, plain symbols.

## Colours

All in `Design/Palette.swift`; views use nothing else, but for `.primary`, `.secondary`, `.tertiary` and the system's fills.

| | For | Never for |
|---|---|---|
| `accent`, `accentInk` (system blue) | what can be tapped or is chosen, the way on the map | decoration |
| `alert` (red) | late, cancelled, not possible | |
| `warn` (orange) | a tight change, a notice | |
| `live` (green) | live, open, works | |
| `walk`, `marker` (grey) | walks; places on the map | |
| `pin` (red) | the destination on the map | |

- **Lines** keep the colour they are known by (`LineColors`, [docs/line-colours.md](../../docs/line-colours.md)): it is what stands on the vehicle. A
  line without one is blue.
- A colour is never the only sign: a word, a symbol or a shape says the same.
- Switches keep the system's green, so there is no `.tint` on the whole app.
- The web app keeps its own four colours; they are not used here.

## Symbols

- SF Symbols only, in one colour, regular or medium weight, outlined; filled only where a symbol is chosen or stands on the map.
- No tile, disc, gradient or border behind a symbol in a list. The round grey buttons of the saved places are the exception: they
  are buttons.
- None where the words are enough, and never two beside each other. A line's badge has its number only.

## Glass

Glass is for controls that float over content (the map's buttons, the sheet, bars), never for the content itself, and never tinted but
for the one main button of a screen.
