# Public holidays in Germany and Austria (stream I, goal 6)

Opening hours say `PH off` or `PH 10:00-16:00`; which days are public holidays depends on where the place is.
`src/holidays.ts` has the rules, `src/opening-hours.ts` asks for the codes at the place's position.

## The rules

- **Switzerland**: unchanged (`swissHoliday`): national days are "all", cantonal ones "some" (the shown text then says
  "may differ on holidays").
- **Austria**: national holidays only (1 Jan, 6 Jan, Easter Monday, 1 May, Ascension, Whit Monday, Corpus Christi,
  15 Aug, 26 Oct, 1 Nov, 8 Dec, 25 and 26 Dec). The states' patron saints' days (Leopold in Vienna and Lower Austria,
  Rupert in Salzburg, …) are school holidays, not days shops close, so they are left out.
- **Germany**: national days, plus each state's own (`DE_STATES` in `holidays.ts`): Epiphany, Women's Day, Easter and
  Whit Sunday in Brandenburg, Corpus Christi, Assumption, World Children's Day, Reformation Day, All Saints, and the Day
  of Repentance and Prayer in Saxony. Days kept only in parts of a state (Corpus Christi in parts of Saxony and
  Thuringia, Assumption in Bavaria's Catholic towns) count as "some", as Switzerland's cantonal days do.

## How the state is known

There is no state boundary file in the app. `tools/build_holiday_grid.py` builds a grid of 0.1° cells
(5.5–17.5°E, 45.5–55.5°N, 120 × 100 cells) from the stops of the feeds: a German stop's DHID carries its municipality
key, whose first two digits are its state (`de:09162:…` → 09, Bavaria); an Austrian or Swiss stop gives its country.
A cell keeps every state with at least two stops in it; a cell where several meet keeps them all, and a day is then
"all" only if it is a holiday in every one of them, "some" if in any.

- Built from DELFI, ÖBB, Wiener Linien and the Swiss feed: 26 s; 6,189 of 12,000 cells hold stops, 626 of them more
  than one code; `src/holiday-grid-data.ts` is 4.6 kB (run-length coded), loaded only once Germany or Austria is
  covered.
- A place in an empty cell takes the codes of the nearest cells with stops (up to 2 cells away); farther out, or
  while the grid loads, every code ("some" on any holiday of the three countries).
- With Switzerland alone, every place is Swiss, as before; the grid is not loaded.

## Limits

- Places in border cells get "some" on a day that is a holiday on only one side; this is honest (it shows "may differ
  on holidays") but less exact than a boundary file.
- Cells mixed with another country (`x`: France, Italy, Czechia, …) count that side as having no holidays of its own.
- Regional parts of states (Augsburg's Peace Festival on 8 Aug, the Catholic parts of Saxony and Thuringia) are not
  told apart; those days are "some" in the whole state.
- Rebuild the grid when the feeds change much: `uv run --no-project --python 3.11 python -I tools/build_holiday_grid.py
  <delfi.zip> <oebb.zip> <wienerlinien.zip> <swiss gtfs.zip> src/holiday-grid-data.ts`.
