# Bern floor and room experiment (#785)

This is a standalone test. No app loads the module. The comparison covers every
overview slab and room in Bern at the default stretch, including level batches,
vertex colours and outlines. It excludes tracks, walls, connectors, pins, shell,
focus, cutaways, first-person mode, routes, and GPU upload time in the timings.

## Gates set before measuring

- Exactly 62 slabs with 86 holes and 60 rooms. Same source order within every
  batch, same triangle and directed outline order, same winding, same level tags.
  Compare every vertex against the web build, including bottom and hole walls.
  Maximum absolute error 0.00001 m per position component, 0.000001 per normal,
  UV or linear colour component. No non-finite values.
- Zero differing RGBA pixels at 1024 × 768 in two non-empty fixed WebGL views,
  an oblique overview and a plan of the lower level. Use the same Three.js
  renderer, camera, lights and materials in each pair.
- Both median and p95 time must be no greater than the current path, separately
  for 20 fresh processes per path and 100 warm builds per path after 10 warmups.
  Alternate order. Start with the same parsed assets and Three.js loaded.
  Include cold Wasm file read, compile and instantiation, packing, crossing,
  output copy and constructing drawable objects. Report memory separately.
  A failed gate keeps the prototype experimental.

## Reproduction and PC result

From the root with npm dependencies installed, Rust's wasm32-unknown-unknown
target and CHROME set to a local Chromium executable, run
`node apps/web/tests/station3d/compare.mjs`. It builds with rustc alone and
extracts the relevant functions and overview loops from the web source in
memory. Keep the extraction boundaries in sync with station3d-solid.ts. The
test uses trusted, closed Bern rings in level order. Other data may trap.

Windows, Ryzen 7 9800X3D, Node 24.15, rustc 1.100, Three.js 0.170, Chromium
156 with SwiftShader. The cold run starts a fresh process per build and uses
the local filesystem cache. Process startup, asset parsing, GPU work and
disposal are outside the timed region.

| Milliseconds | Current median | Rust median | Current p95 | Rust p95 |
| ------------ | -------------: | ----------: | ----------: | -------: |
| Cold         |          58.69 |       17.20 |       91.18 |    27.73 |
| Warm         |          15.99 |        4.85 |       21.89 |     6.92 |

Both paths produced 1,562,376 attribute bytes. Median cold process peak RSS
was 86,902 KiB for current and 75,758 KiB for Rust. The respective median RSS
increases during construction were 19,982 and 7,104 KiB. These include Node
and allocator effects. The 80,590-byte Wasm module had 7,274,496 bytes of
linear memory after both the first and last build.

All 122 features matched individually and in batches, with 10,508 triangles
and 7,305 outline segments. Positions, UVs and colours matched exactly under
both palettes. Maximum normal error was 5.97e-8 or less. The overview and
level −1 plan had 32,740 and 39,987 foreground pixels and zero differing pixels.
The plan isolates the lower slab meshes and their outlines. Local mutations
removing a hole, swapping triangle vertices, shifting an outline and changing a
room colour each failed the comparison.

## What still needs an iPhone

There is no Swift bridge here. StationWorldBuilder.prism shades undersides
and room sides differently and draws top edges and selected verticals. Use
the Swift output as the native reference. The PC results cover web only.

1. In a separate test build, expose the same Bern inputs and Rust buffers
   beside Swift's overview slabs and rooms. Preserve the native colours and
   edge selection. Run iPhone tests only through `apps/ios/scripts/mac-tests.sh`
   on the pushed branch. Its simulator cannot establish device performance.
2. On one real iPhone with the same release settings, compare both fixed views,
   winding, holes, materials and features. Measure the same cold and warm
   samples including Swift packing, the native call and drawable buffer copies.
   Record peak resident memory and first rendered frame separately. Keep the
   change out of the app until the native gates pass.
