# kante/scripts/fetch

One part a region: `<region>.sh` fetches the raw inputs of a region other than Switzerland (whose inputs
`../fetch-data.sh` has always fetched itself, into `data/raw/`). `../fetch-data.sh` runs the parts of the regions
`KANTE_REGIONS` names (`ch,de,at`; the same variable `kante build` reads), after Switzerland's inputs, each in a shell
of its own.

A part

- is sourced, with `set -euo pipefail`, in the `kante/` folder; it has `fetch <url> <dest> [check [max seconds]]`
  (keeps a file that is there unless `--refresh`; downloads beside it and replaces it only when whole; a `.zip` must
  be one), `young <file> <days>`, `$RAW`, `$UA`, `$refresh`, `$REGION` and `$REGION_RAW` (`$RAW/<region>`);
- writes only under `$REGION_RAW`, each file where the engine's region table expects it
  (`../../engine/crates/core/src/region/<region>.rs`; `kante regions --regions <region>` prints the paths): add the
  line there and the download here;
- has a section a stream (timetable and registry: A; map: D; registers, terrain, search: F): add to yours;
- keeps the file there is when a download fails, and fails (a non-zero status) only when an input the build cannot do
  without is missing: the script then warns and goes on, or stops with `KANTE_REQUIRE_REGIONS=1`;
- asks politely: one download at a time, a pause between two from the same server, the script's `$UA`, nothing that
  names a person. What is downloaded is data, never run. Credentials (Austria's national timetable needs an account)
  come from the host's environment, never from this repository; without them the part says so and leaves that input out.
