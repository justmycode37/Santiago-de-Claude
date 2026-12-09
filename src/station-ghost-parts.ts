// ---------- What the tilted map's glass station takes from a hand-made station model ----------
// src/app/station-ghost.ts draws a station with a model (stations3d/<key>.js) from its solid (.solid.js) and two parts
// of the model: its real roofs and halls (shellMesh) and the rings of its floors at and above the street. The build
// puts those parts of each model into a small file of its own (scripts/pack-station-ghosts.mts), so a tilt need not
// load the whole model (Bern's: 635 kB, most of it the routing graph).

/** The parts of a station model the glass station is drawn with. */
export interface GhostParts {
  shellMesh: StationShellMesh[];
  /** The rings of its floors and platforms at and above the street. */
  floors: XY[][];
}

export function ghostParts(model: StationModel): GhostParts {
  return {
    shellMesh: model.shellMesh ?? [],
    floors: model.areas.filter((a) => a.level >= 0 && (a.kind === 'platform' || a.kind === 'floor')).map((a) => a.ring),
  };
}
