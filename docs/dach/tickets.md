# Ticket links: what was seen in a browser (stream I)

Working notes of the branch `t3/germany-austria-support`. The app links the shop of the country a journey starts in
(`src/ticket-links.ts`): sbb.ch for Switzerland and Liechtenstein, bahn.de for Germany, ÖBB's shop for Austria.

Checked on 14 Dec 2026 in a real browser (Brave, a private window, driven by hand through the desktop). The
automated preview browser cannot check either shop: bahn.de answers it with its bot page (error 751) and ÖBB's shop
with Cloudflare's "Just a moment…".

| Link | What the page did |
|---|---|
| `https://www.bahn.de/buchung/fahrplan/suche#sts=true&so=Berlin%20Hbf&zo=M%C3%BCnchen%20Hbf&soid=A%3D1%40L%3D8011160%40&zoid=A%3D1%40L%3D8000261%40&hd=2026-12-20T10%3A00%3A00&hza=D&kl=2` | The result list "Berlin Hbf – München Hbf", So. 20. Dez. 2026, first connection 10:36 (ICE 1007), prices shown, "Weiter" to book. |
| the same with `so`/`zo` names only (Hamburg Hbf → Köln Hbf), no `soid`/`zoid` | "Keine Verbindungen gefunden", the date fell back to today: **names alone do not work**; the app then links bahn.de's empty search. |
| `https://shop.oebbtickets.at/de/ticket?stationOrigEva=8103000&stationDestEva=8100002&outwardDateTime=2026-12-20T10:00` | The search form filled in: Von "Wien Hbf (U)", Nach "Salzburg Hbf", 20.12.2026, 10:00, ab. One tap on "Suchen" lists the connections from 10:28 (RJX 860). |
| `https://shop.oebbtickets.at/de/ticket?stationOrigName=Innsbruck%20Hbf&stationDestName=Graz%20Hbf&outwardDateTime=2026-12-21T09:00` | Straight to the connections, Innsbruck Hbf › Graz Hbf, Mo, 21. Dez 2026, from 09:17, with prices. |

sbb.ch's link is the one the app had (`/en/offer?stops=…`), unchanged.

What the app does:

- Swiss start: sbb.ch for this connection when both ends have a 7-digit UIC number (a German or Austrian end has one
  too: 80…, 81…); else sbb.ch's start page.
- German start: bahn.de with both EVA numbers, else bahn.de's empty search (a link with names only finds nothing).
- Austrian start: ÖBB by EVA numbers, else by names.
- Any other start, or one whose country its id does not say (the Swiss timetable's Milano Centrale, Paris): sbb.ch,
  as before Germany and Austria came. The country is `countryOf()` of `src/station-id.ts`.
- The button names the shop ("Ticket · bahn.de", "Ticket · ÖBB"; sbb.ch keeps "Get ticket"), and so does its
  screen-reader name.

For the engine (contracts.md): German and Austrian stations should carry their EVA number where one exists (DELFI's
DHIDs do not contain it); without it a German journey gets only bahn.de's search.

Regional shops (MVV, VBB, Wiener Linien …) were not looked at.
