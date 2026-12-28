import * as T from 'three';

// Bern test only. Pass the closed rings unmodified. The app supplies its theme,
// creates materials and draws the returned attributes, including outlines.
export function draw(wasm, model, solid, palette, stretch, cutaway) {
  const { top, deep, room, pins } = palette;
  const input = [...model.bbox, stretch];
  for (const colour of [top, deep, room, pins.shop, pins.service, pins.food, pins.toilets])
    input.push(...new T.Color(colour).toArray());
  input.push(solid.levels.length, ...solid.levels.map((l) => l.id), solid.slabs.length + solid.rooms.length);
  function rings(list) {
    input.push(list.length);
    for (const ring of list) {
      input.push(ring.length);
      for (const p of ring) input.push(p[0], p[1]);
    }
  }
  for (const s of solid.slabs) {
    input.push(s.level, s.z, 0, 0);
    rings(s.rings);
  }
  const kinds = { room: 1, shop: 2, service: 3, food: 4, toilets: 5 };
  for (const r of solid.rooms) {
    input.push(r.level, r.z, kinds[r.kind], r.height);
    rings([r.ring]);
  }
  const ptr = wasm.reserve(input.length);
  new Float64Array(wasm.memory.buffer, ptr, input.length).set(input);
  const start = wasm.geometry();
  const view = new Float32Array(wasm.memory.buffer, start);
  const floats = view.slice(0, view[0]);
  let at = 1;
  function attribute(n, size = 3) {
    const begin = at;
    at += n * size;
    return new T.BufferAttribute(floats.subarray(begin, at), size);
  }
  const world = new T.Group();
  const line = new T.LineBasicMaterial({ color: palette.outline, transparent: true, opacity: 0.35 });
  while (at < floats.length) {
    const slab = floats[at++],
      level = floats[at++],
      n = floats[at++],
      edges = floats[at++];
    const g = new T.BufferGeometry()
      .setAttribute('position', attribute(n))
      .setAttribute('normal', attribute(n))
      .setAttribute('uv', attribute(n, 2))
      .setAttribute('color', attribute(n));
    world.add(new T.LineSegments(new T.BufferGeometry().setAttribute('position', attribute(edges)), line));
    const mesh = new T.Mesh(g, cutaway(new T.MeshLambertMaterial({ vertexColors: true })));
    if (slab) mesh.userData.level = level;
    world.add(mesh);
  }
  if (at !== floats.length) throw Error('Invalid geometry size');
  return world;
}
