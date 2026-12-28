# Bern native comparison (#785)

The reference is the iPhone app's own StationWorld.make with only the 62 slabs
(86 holes) and 60 rooms of Bern. The second view isolates the slabs of level
−1. Both use the light look and 2.2 stretch. The benchmark decodes the same
two repository scripts embedded in the experimental engine. It never loads a
station over the network or replaces the view on screen.

The [web experiment](../../../apps/web/tests/station3d/README.md) uses a
different mesh layout. Swift keeps closing vertices, indexed triangles, top
edges and selected uprights. It dims the undersides and the sides of rooms.
The native comparison preserves these choices and shares ear and bridge
predicates with the web experiment.

## One bundled run

Use `apps/ios/scripts/mac-tests.sh` on the pushed integration branch. The
runner builds the simulator library with the feature enabled and discovers
`BernGeometryTests/testBernOverviewAndLowerFloor` as an app test. Look for
`BERN785` in the saved app test log (`logs/<commit>/parts/01.log` on the
runner). The short summary omits benchmark output. The simulator records
timings but cannot establish phone performance.

## Device handoff

The current runner has no physical-device job. A separately authorized,
signed, optimized Debug phone build needs both of these settings together.

- Set `SANTIAGO_BERN_BENCH=1` for the existing engine build with the
  aarch64-apple-ios slice. Rebuild the XCFramework from this commit.
- Preserve DEBUG, add BERN_BENCH to Swift compilation conditions, and use
  Swift optimization -O. No project change is required.

With existing phone tooling, launch with `SANTIAGO_SCENE=station-bern:bench`
or `SANTIAGO_SCENE=station-bern:bench-rust-first` and capture the app console
through `BERN785 fidelity passed` or a failure. This reuses the station debug
scene. The engine-bench scene makes trip requests and would contaminate this
measurement. Normal device builds omit the feature and the Swift benchmark.

## Reading the measurements

- First calls are separate. Only the first path in a fresh process supplies a
  cold sample. Alternate the two scene arguments across 40 fresh launches for
  20 cold samples per path. One launch gives no cold median or p95.
- Each launch also alternates 10 warmups and 100 measured builds per path.
  Timing starts with the decoded plan and includes Swift input packing, Rust,
  copying the returned arrays into MeshData, freeing their Rust owner and
  making SceneKit materials, geometry copies and nodes. It excludes decoding,
  rendering, readback and teardown. Footprint and lifetime peak are for the
  whole app, in bytes. They include unrelated startup work.
- Require Rust median and nearest-rank p95 no higher than Swift for both cold
  and warm. Warm regression is printed, never used to fail a shared simulator
  on timing noise. The speed decision needs the phone results.
- Require identical ordered indices and vertex counts for bodies and lines,
  position and cut-height error at most 0.00001 m, colour and normal error at
  most 0.000001, identical UVs and zero changed pixels in both 1024 × 768
  SceneKit snapshots. Each must contain more than 10,000 foreground pixels.
  The comparison disables cutaways. Neither snapshot measures the time to
  the first frame of a full station on screen.
