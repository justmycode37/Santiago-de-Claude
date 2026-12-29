# What the AR camera saw

Text with its place in the picture, and what follows from it. No pictures are kept here. The rules are explained in [docs/ar-matching.md](../../docs/ar-matching.md).

| File | What it holds | Checked by |
| --- | --- | --- |
| `signs.json` | 162 photos of stop signs ([where from](../../tools/scan-ocr-bench/README.md)): what the website's reader read (`lines`: text, how sure, x, y, width, height as shares of the picture), and what the shared matching makes of it (`recognised`, `stop`, `edge`, `why`) | the shared matching, all three apps |
| `sign-rules.json` | Written cases, one for each rule about signs | the shared matching |
| `displays.json` | Written cases, one for each rule about a vehicle's display | the shared matching |
| `vehicle-replays.json` | Vehicles followed over several pictures, and the labels, banners and OCR targets recorded before the move to Rust | Rust tracks and evidence, iPhone labels and banners |

What the matching answered in `signs.json` is **not the truth**: it misses signs. The apps' tests check that they give the same. What really stands on each photo is in
`tools/scan-ocr-bench/manifest.json`, and the shared matching is checked against that. The trams filmed in Bern are in `tools/display-bench/`.

The shared matching's tests are in `engine/rust/crates/sight/tests` (`cargo test -p kante-sight` in `engine/rust`), the iPhone's are `ScanSessionTests` and
`VehicleReplayTests`. The two recorded files are made by `apps/ios/scripts/scan-fixture.mjs` (and what the matching makes of the photos by `cargo run --release -p kante-sight --example recorded`) and `apps/ios/scripts/ar-replay-fixture.mjs`; the two others are written by hand.

In the written cases a text is `[text, how sure, x, y, width, height]`, and `why` says what the case is there for. `board` is a list of `[line, destination, vias]`, or `"bern"`
for the four departures in `rules.rs`; `wanted`, `is`, `kinds` and `before` count its rows and the stops on the way from 0. Which stops are around in `sign-rules.json` stands in
`rules.rs` too.
