// The network and the clock's pauses as they are, taken before the page of the tests (setupTranslateDom) puts its own in their place. Import it first.
export const realFetch = globalThis.fetch,
  realTimeout = globalThis.setTimeout;
