# The levels of a station on the website's map

The shared map draws them and decides what is open: [Levels of a station](map-engine.md#levels-of-a-station). How it looks is the iPhone's: [apps/ios/docs/world-levels.md](../apps/ios/docs/world-levels.md).
Here is only what the website does round it, in the new look ([look-13.md](look-13.md)). It needs neither the add-on "3D stations" nor the engine's server.

## What is loaded when

| When | What |
| --- | --- |
| The map has started | The levels are switched on (`levels`), and the map tells its list of stations (`levels.places`) |
| The map rests and a station is near | `src/app/levels/index.ts` and `styles/levels.css` |
| "Stations in 3D" in the menu | `src/app/levels/list.ts` |

The map itself reads the part of `stations/stations.bin` a station needs, by byte range; the site's server has to answer ranges (`scripts/dev.mts` does).

## The files in `apps/web/src/app/levels/`

- `places.ts` starts it all and knows the stations by key, for the list and for a station's page.
- `index.ts` reads what the map says of the station that is looked at (`levels.state`), sends the choice (`levels.choice`) and where the journey's walk is (`levels.play`). A platform's sign is tapped like every stop on the map (`transit.ts`).
- `button.ts` is the picker, `list.ts` the list, `matching.ts` its search.
- `words.ts` says which words of a level's name are ours, to be translated (`shared/i18n`), and which are names. A new model with a new word: `test_look_levels.mts` names it.

## Not as on the iPhone

- The phone's sensors do not choose the level: only how far along the journey one is.
- The signs of a level are not read out one by one: the picker says the level and its name.
