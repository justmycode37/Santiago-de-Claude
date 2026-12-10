// Copy this file to config.js (it is not committed) to change the settings below.
// Without config.js live data comes from the hosted engine.
//
// kanteUrl: the Kante engine journeys, departure boards and live data come from (see docs/journeys.md). Leave it
// out for the hosted engine (https://kante.omniroute.app), set e.g. 'http://127.0.0.1:8080' for one on this
// machine, or '' to switch it off (the app then says that journeys and departures are unavailable; the map,
// search, events and places keep working).
// For a quick test without config.js, add ?kante=http://127.0.0.1:8080 to the page address (only an engine on this
// machine is accepted that way; any other ?kante=<url> is ignored); ?kante=off or ?engine=off switches it off.
// engine.js, the engine's one client, reads it.
//
// cassieUrl: the server of the Cassie add-on, the voice assistant (docs/cassie.md). Left out: the one on this machine,
// http://127.0.0.1:8787 (cd cassie && uv run python -m cassie). '' switches Cassie off. ?cassie=http://127.0.0.1:9000
// picks another one on this machine for a quick test; ?cassie=off switches it off.
window.APP_CONFIG = {
  // kanteUrl: 'http://127.0.0.1:8080',
  // cassieUrl: 'https://cassie.example.ch',
};
