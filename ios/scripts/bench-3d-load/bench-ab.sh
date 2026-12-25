#!/bin/bash
# Alternating release A/B benchmark for 3D map loading on a single dedicated runner (GitHub macos-26).
# Builds BASE_SHA and NEW_SHA once in release, records any missing swisstopo tiles once into cache,
# then alternates VIEW_ROUNDS (default 5) of 4 cities (cold 4G + warm disk + flight) and
# TURN_ROUNDS (default 3) of 180-deg turns (right after whole & ~2 s before whole) + tilt-up.
set -euo pipefail

REPO="$(cd "$(dirname "$0")/../../.." && pwd)"
HERE="$(cd "$(dirname "$0")" && pwd)"
BASE_SHA="${1:?Usage: bench-ab.sh BASE_SHA NEW_SHA NEW_LABEL [VIEW_ROUNDS] [TURN_ROUNDS]}"
NEW_SHA="${2:?missing NEW_SHA}"
NEW_LABEL="${3:-new}"
VIEW_ROUNDS="${4:-5}"
TURN_ROUNDS="${5:-3}"
CITIES="${WORLD_BENCH_CITY:-zurich,bern,lauterbrunnen,zermatt}"
WORK="${RUNNER_TEMP:-${TMPDIR:-/tmp}}/bench-3d-load"
OUT="${BENCH_OUT_DIR:-$PWD/bench-out}"
mkdir -p "$WORK" "$OUT"
S="$REPO/ios/Santiago"

setup_pkg() {
  local pkg="$1" src_root="$2"
  mkdir -p "$pkg/Sources/Santiago" "$pkg/Tests/SantiagoTests"
  find "$pkg/Sources/Santiago" "$pkg/Tests/SantiagoTests" -maxdepth 1 -type l -delete
  for f in "$src_root"/ios/Santiago/World/Model/*.swift "$src_root"/ios/Santiago/World/Model/*/*.swift "$src_root"/ios/Santiago/World/*/*.swift; do
    [ -e "$f" ] || continue
    local base="$(basename "$f")"
    case "$base" in
      TunnelHeights.swift|WorldLayer.swift|WorldScenes.swift|WorldParts.swift|SightStandIn.swift|WorldRides.swift|TrafficPart.swift|TrafficShader.swift|Traffic.swift|VehicleModel.swift|ModelShader.swift|TrafficModels.swift) continue ;;
    esac
    local rel="${f#$src_root/ios/Santiago/World/}"
    ln -sf "$f" "$pkg/Sources/Santiago/${rel//\//-}"
  done
  ln -sf "$src_root/ios/Santiago/Map/Model/MapBand.swift" "$pkg/Sources/Santiago/MapBand.swift"
  ln -sf "$src_root/ios/Santiago/Map/Model/MapZoom.swift" "$pkg/Sources/Santiago/MapZoom.swift"
  [ -e "$src_root/ios/Santiago/Map/Model/SignGround.swift" ] && ln -sf "$src_root/ios/Santiago/Map/Model/SignGround.swift" "$pkg/Sources/Santiago/SignGround.swift"
  [ -e "$src_root/ios/Santiago/Live/Model/LiveGeo.swift" ] && ln -sf "$src_root/ios/Santiago/Live/Model/LiveGeo.swift" "$pkg/Sources/Santiago/LiveGeo.swift"
  ln -sf "$src_root/ios/SantiagoTests/WorldPicture.swift" "$pkg/Tests/SantiagoTests/WorldPicture.swift"
  ln -sf "$src_root/ios/SantiagoTests/RepoFiles.swift" "$pkg/Tests/SantiagoTests/RepoFiles.swift"
  ln -sf "$HERE/WorldLoadBenchTests.swift" "$pkg/Tests/SantiagoTests/WorldLoadBenchTests.swift"
  cat > "$pkg/Package.swift" <<'PKG'
// swift-tools-version:6.2
import PackageDescription
let settings: [SwiftSetting] = [
  .swiftLanguageMode(.v5),
  .defaultIsolation(MainActor.self),
  .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
  .enableUpcomingFeature("InferIsolatedConformances"),
]
let package = Package(
  name: "WorldBench",
  platforms: [.macOS(.v15)],
  targets: [
    .target(name: "Santiago", path: "Sources/Santiago", swiftSettings: settings),
    .testTarget(name: "SantiagoTests", dependencies: ["Santiago"], path: "Tests/SantiagoTests", swiftSettings: settings),
  ]
)
PKG
}

extract_commit() {
  local sha="$1" dest="$2"
  rm -rf "$dest"
  mkdir -p "$dest"
  local extra=""
  git -C "$REPO" cat-file -e "$sha:ios/Santiago/Map/Model/SignGround.swift" 2>/dev/null && extra="$extra ios/Santiago/Map/Model/SignGround.swift"
  git -C "$REPO" cat-file -e "$sha:ios/Santiago/Live/Model/LiveGeo.swift" 2>/dev/null && extra="$extra ios/Santiago/Live/Model/LiveGeo.swift"
  git -C "$REPO" archive "$sha" -- \
    ios/Santiago/World \
    ios/Santiago/Map/Model/MapBand.swift \
    ios/Santiago/Map/Model/MapZoom.swift \
    $extra \
    ios/SantiagoTests/WorldPicture.swift \
    ios/SantiagoTests/RepoFiles.swift | tar -x -C "$dest"
}

BASE_SHORT="$(git -C "$REPO" rev-parse --short "$BASE_SHA")"
NEW_SHORT="$(git -C "$REPO" rev-parse --short "$NEW_SHA")"
BASE_SRC="$WORK/src-base-$BASE_SHORT"
BASE_PKG="$WORK/pkg-base-$BASE_SHORT"
NEW_SRC="$WORK/src-new-$NEW_SHORT"
NEW_PKG="$WORK/pkg-new-$NEW_SHORT"

echo "=== Extracting base ($BASE_SHORT) and $NEW_LABEL ($NEW_SHORT) ==="
if [ ! -x "$BASE_PKG/.build/release/WorldBenchPackageTests.xctest/Contents/MacOS/WorldBenchPackageTests" ]; then
  extract_commit "$BASE_SHA" "$BASE_SRC"
  setup_pkg "$BASE_PKG" "$BASE_SRC"
  echo "=== Building base ($BASE_SHORT) in release ==="
  (cd "$BASE_PKG" && SANTIAGO_RESOURCES="$S/Resources/Data" swift build -c release --build-tests -Xswiftc -enable-testing) > "$OUT/build-base.log" 2>&1 || { tail -n 60 "$OUT/build-base.log"; exit 1; }
else
  echo "=== Reusing cached release build for base ($BASE_SHORT) ==="
  ln -sf "$HERE/WorldLoadBenchTests.swift" "$BASE_PKG/Tests/SantiagoTests/WorldLoadBenchTests.swift"
  (cd "$BASE_PKG" && SANTIAGO_RESOURCES="$S/Resources/Data" swift build -c release --build-tests -Xswiftc -enable-testing) > "$OUT/build-base.log" 2>&1 || { tail -n 60 "$OUT/build-base.log"; exit 1; }
fi
extract_commit "$NEW_SHA" "$NEW_SRC"
setup_pkg "$NEW_PKG" "$NEW_SRC"
echo "=== Building $NEW_LABEL ($NEW_SHORT) in release ==="
(cd "$NEW_PKG" && SANTIAGO_RESOURCES="$S/Resources/Data" swift build -c release --build-tests -Xswiftc -enable-testing) > "$OUT/build-$NEW_LABEL.log" 2>&1 || { tail -n 60 "$OUT/build-$NEW_LABEL.log"; exit 1; }

echo "=== Recording any missing swisstopo tile responses (no artificial delay) ==="
(cd "$BASE_PKG" && SANTIAGO_RESOURCES="$S/Resources/Data" WORLD_LOAD_BENCH=1 WORLD_BENCH_RECORD_ONLY=1 WORLD_BENCH_CITY="$CITIES" WORLD_BENCH_TURN=1 WORLD_BENCH_LABEL="rec-base" WORLD_BENCH_ROUNDS=1 \
  swift test --skip-build -c release --filter WorldLoadBenchTests) > "$OUT/rec-base.log" 2>&1 || { tail -n 60 "$OUT/rec-base.log"; exit 1; }
(cd "$NEW_PKG" && SANTIAGO_RESOURCES="$S/Resources/Data" WORLD_LOAD_BENCH=1 WORLD_BENCH_RECORD_ONLY=1 WORLD_BENCH_CITY="$CITIES" WORLD_BENCH_TURN=1 WORLD_BENCH_LABEL="rec-new" WORLD_BENCH_ROUNDS=1 \
  swift test --skip-build -c release --filter WorldLoadBenchTests) > "$OUT/rec-new.log" 2>&1 || { tail -n 60 "$OUT/rec-new.log"; exit 1; }
echo "Recorded tiles in cache: $(ls ~/Library/Caches/santiago-world-bench/recorded-net/ 2>/dev/null | wc -l | tr -d ' ')"

ROWS="$OUT/rows.tsv"
rm -f "$ROWS"
BD_BASE="$OUT/bd-base.txt"
BD_NEW="$OUT/bd-new.txt"
: > "$BD_BASE"
: > "$BD_NEW"

LOAD_START="$(sysctl -n vm.loadavg)"
JUMP_FLAG="${WORLD_BENCH_JUMP:-0}"
PIC_DIR=""
[ "${BENCH_PICTURES:-0}" = "1" ] && PIC_DIR="$OUT/pictures"
echo "=== Alternating $VIEW_ROUNDS view rounds ($CITIES, cold 4G + warm disk + jump=$JUMP_FLAG + flight) ==="
for r in $(seq 1 "$VIEW_ROUNDS"); do
  r_pic=""
  [ "$r" = "1" ] && r_pic="$PIC_DIR"
  echo "--- View round $r/$VIEW_ROUNDS: base ($BASE_SHORT) load=$(sysctl -n vm.loadavg) ---"
  log_b="$OUT/view-base-r$r.log"
  (cd "$BASE_PKG" && SANTIAGO_RESOURCES="$S/Resources/Data" WORLD_LOAD_BENCH=1 WORLD_BENCH_SKIP_WARMUP=1 WORLD_BENCH_DIAG=1 \
    WORLD_BENCH_CITY="$CITIES" WORLD_BENCH_WIFI=0 WORLD_BENCH_TURN=0 WORLD_BENCH_LEAP=0 WORLD_BENCH_JUMP="$JUMP_FLAG" \
    WORLD_BENCH_PICTURES_DIR="$r_pic" WORLD_BENCH_LABEL="base" WORLD_BENCH_ROUNDS=1 \
    swift test --skip-build -c release --filter WorldLoadBenchTests) > "$log_b" 2>&1 || { tail -n 60 "$log_b"; exit 1; }
  [ "$r" = "1" ] && { grep -A 45 "STAGE BREAKDOWN" "$log_b" > "$BD_BASE" || true; }
  grep -E "^(BENCH_ROW|FLIGHT_ROW|JUMP_ROW)" "$log_b" >> "$ROWS"

  echo "--- View round $r/$VIEW_ROUNDS: $NEW_LABEL ($NEW_SHORT) load=$(sysctl -n vm.loadavg) ---"
  log_n="$OUT/view-$NEW_LABEL-r$r.log"
  (cd "$NEW_PKG" && SANTIAGO_RESOURCES="$S/Resources/Data" WORLD_LOAD_BENCH=1 WORLD_BENCH_SKIP_WARMUP=1 WORLD_BENCH_DIAG=1 \
    WORLD_BENCH_CITY="$CITIES" WORLD_BENCH_WIFI=0 WORLD_BENCH_TURN=0 WORLD_BENCH_LEAP=0 WORLD_BENCH_JUMP="$JUMP_FLAG" \
    WORLD_BENCH_PICTURES_DIR="$r_pic" WORLD_BENCH_LABEL="$NEW_LABEL" WORLD_BENCH_ROUNDS=1 \
    swift test --skip-build -c release --filter WorldLoadBenchTests) > "$log_n" 2>&1 || { tail -n 60 "$log_n"; exit 1; }
  [ "$r" = "1" ] && { grep -A 45 "STAGE BREAKDOWN" "$log_n" > "$BD_NEW" || true; }
  grep -E "^(BENCH_ROW|FLIGHT_ROW|JUMP_ROW)" "$log_n" >> "$ROWS"
done

if [ "$TURN_ROUNDS" -gt 0 ]; then
  echo "=== Alternating $TURN_ROUNDS turn & tilt rounds (180-deg turn after whole & 2 s before whole + tilt-up) ==="
  for r in $(seq 1 "$TURN_ROUNDS"); do
    echo "--- Turn round $r/$TURN_ROUNDS: base ($BASE_SHORT) load=$(sysctl -n vm.loadavg) ---"
    log_b="$OUT/turn-base-r$r.log"
    (cd "$BASE_PKG" && SANTIAGO_RESOURCES="$S/Resources/Data" WORLD_LOAD_BENCH=1 WORLD_BENCH_SKIP_WARMUP=1 WORLD_BENCH_DIAG=1 \
      WORLD_BENCH_SKIP_VIEWS=1 WORLD_BENCH_TURN=1 WORLD_BENCH_LABEL="base" WORLD_BENCH_ROUNDS=1 \
      swift test --skip-build -c release --filter WorldLoadBenchTests) > "$log_b" 2>&1 || { tail -n 60 "$log_b"; exit 1; }
    grep -E "^TURN_ROW" "$log_b" >> "$ROWS"

    echo "--- Turn round $r/$TURN_ROUNDS: $NEW_LABEL ($NEW_SHORT) load=$(sysctl -n vm.loadavg) ---"
    log_n="$OUT/turn-$NEW_LABEL-r$r.log"
    (cd "$NEW_PKG" && SANTIAGO_RESOURCES="$S/Resources/Data" WORLD_LOAD_BENCH=1 WORLD_BENCH_SKIP_WARMUP=1 WORLD_BENCH_DIAG=1 \
      WORLD_BENCH_SKIP_VIEWS=1 WORLD_BENCH_TURN=1 WORLD_BENCH_LABEL="$NEW_LABEL" WORLD_BENCH_ROUNDS=1 \
      swift test --skip-build -c release --filter WorldLoadBenchTests) > "$log_n" 2>&1 || { tail -n 60 "$log_n"; exit 1; }
    grep -E "^TURN_ROW" "$log_n" >> "$ROWS"
  done
fi

LOAD_END="$(sysctl -n vm.loadavg)"
OFFLINE_MISSES="$(grep -h "OFFLINE_MISS" "$OUT"/view-*.log "$OUT"/turn-*.log 2>/dev/null | wc -l | tr -d ' ')"

SUMMARY="$OUT/summary.md"
python3 - "$ROWS" "base" "$NEW_LABEL" "$BASE_SHORT" "$NEW_SHORT" "$VIEW_ROUNDS" "$TURN_ROUNDS" "$LOAD_START" "$LOAD_END" "$OFFLINE_MISSES" > "$SUMMARY" <<'PY'
import sys, statistics
from collections import defaultdict

rows_path, base_lbl, new_lbl, base_sha, new_sha, v_rounds, t_rounds, load_s, load_e, misses = sys.argv[1:11]
data = defaultdict(list)
flight = defaultdict(list)
turn = defaultdict(list)
jump = defaultdict(list)
with open(rows_path) as f:
    for line in f:
        p = line.rstrip("\n").split("\t")
        if p[0] == "BENCH_ROW":
            data[(p[1], p[2], p[3])].append([float(x) for x in p[4:]])
        elif p[0] == "FLIGHT_ROW":
            flight[p[1]].append([float(x) for x in p[2:]])
        elif p[0] == "TURN_ROW":
            turn[(p[1], p[2], p[3], p[4])].append([float(x) for x in p[5:]])
        elif p[0] == "JUMP_ROW":
            jump[(p[1], p[2])].append([float(x) for x in p[3:]])

def med(xs): return statistics.median(xs) if xs else 0.0
def worst(xs): return max(xs) if xs else 0.0

print(f"## 3D Load A/B Benchmark: `base` (`{base_sha}`) vs `{new_lbl}` (`{new_sha}`)")
print(f"- View rounds: {v_rounds} alternating | Turn/tilt rounds: {t_rounds} alternating | Offline misses: {misses}")
print(f"- Load avg: start `{load_s}` -> end `{load_e}`")

print("\n### Complete Picture & Key Milestones (median / worst across rounds)")
print("| Place | Mode | Build | Seen (med/worst) | 3D shown | Ground cov | 1st house (med/worst) | Near houses (med/worst) | Complete (med/worst) | Bldgs req / MB | Total wire MB | Prep p99 (med/worst) |")
print("|---|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|")
for city in ["zurich", "bern", "lauterbrunnen", "zermatt", "geneva"]:
    for mode in ["cold 4G", "warm disk"]:
        for lbl in [base_lbl, new_lbl]:
            rs = data[(lbl, city, mode)]
            if not rs: continue
            c = list(zip(*rs))
            seen = [max(r[2], r[3]) for r in rs]
            breq = int(med(c[21])) if len(c) > 21 else 0
            bmb = med(c[22]) if len(c) > 22 else 0.0
            print(f"| {city} | {mode} | {lbl} | {med(seen):.2f}s / {worst(seen):.2f}s | {med(c[2]):.2f}s | {med(c[3]):.2f}s | {med(c[5]):.2f}s / {worst(c[5]):.2f}s | {med(c[6]):.2f}s / {worst(c[6]):.2f}s | {med(c[7]):.2f}s / {worst(c[7]):.2f}s | {breq} / {bmb:.2f} MB | {med(c[12]):.2f} | {med(c[17]):.2f} / {worst(c[17]):.2f}ms |")

print("\n### Complete Picture Deltas (`new` vs `base`, median)")
print("| Place | Mode | Base complete | New complete | Delta | Base near houses | New near houses | Base bldgs | New bldgs | Base wire | New wire |")
print("|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|")
for city in ["zurich", "bern", "lauterbrunnen", "zermatt", "geneva"]:
    for mode in ["cold 4G", "warm disk"]:
        rb, rn = data[(base_lbl, city, mode)], data[(new_lbl, city, mode)]
        if not rb or not rn: continue
        cb, cn = list(zip(*rb)), list(zip(*rn))
        fb, fn = med(cb[7]), med(cn[7])
        pct = (fn - fb) / fb * 100.0 if fb > 0 else 0.0
        nb, nn = med(cb[6]), med(cn[6])
        bb, bn = (int(med(cb[21])), int(med(cn[21]))) if len(cb) > 21 else (0, 0)
        wb, wn = med(cb[12]), med(cn[12])
        print(f"| {city} | {mode} | {fb:.2f}s | {fn:.2f}s | {pct:+.1f}% | {nb:.2f}s | {nn:.2f}s | {bb} | {bn} | {wb:.2f} MB | {wn:.2f} MB |")

if turn:
    print("\n### 180° Turns (1 s spin after whole & ~2 s before whole) & Tilt-Up (median / worst)")
    print("| Place | Scenario | Mode | Build | Ring@0 | Drawn@0 | Min drawn (med/min) | Mean drawn | Drawn@end | Empty f | Bare f | 1st new (med/worst) | Near stand (med/worst) | Settle (med/worst) | Reqs / MB | Prep p99 |")
    print("|---|---|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|")
    order = [
        ("zurich", "turn-whole"), ("zurich", "turn-early"),
        ("bern", "turn-whole"), ("bern", "turn-early"),
        ("zurich", "tilt-up"), ("lauterbrunnen", "tilt-up"),
    ]
    for city, sc in order:
        for mode in ["cold 4G", "warm disk"]:
            for lbl in [base_lbl, new_lbl]:
                rs = turn[(lbl, city, sc, mode)]
                if not rs: continue
                c = list(zip(*rs))
                print(f"| {city} | {sc} | {mode} | {lbl} | {int(med(c[0]))} | {int(med(c[1]))} | {int(med(c[2]))} / {int(min(c[2]))} | {med(c[3]):.1f} | {int(med(c[4]))} | {int(med(c[5]))} | {int(med(c[6]))} | {med(c[7]):.2f}s / {worst(c[7]):.2f}s | {med(c[8]):.2f}s / {worst(c[8]):.2f}s | {med(c[9]):.2f}s / {worst(c[9]):.2f}s | {int(med(c[10]))} / {med(c[11]):.2f}MB | {med(c[12]):.2f}ms |")

if jump:
    print("\n### Warm Jumps (Bern -> cached Zürich disk-jump & return jump to Bern, median / worst)")
    print("| Jump | Build | Land | Ground cov | Ground rdy | 1st house | Near houses | Complete (med/worst) | Prep p99 | GPU MB |")
    print("|---|---|---:|---:|---:|---:|---:|---:|---:|---:|")
    for kind in ["disk-jump", "return-jump"]:
        for lbl in [base_lbl, new_lbl]:
            rs = jump[(lbl, kind)]
            if not rs: continue
            c = list(zip(*rs))
            print(f"| {kind} | {lbl} | {med(c[0])*1000:.0f}ms | {med(c[1])*1000:.0f}ms | {med(c[2])*1000:.0f}ms | {med(c[3])*1000:.0f}ms | {med(c[4])*1000:.0f}ms | {med(c[5])*1000:.0f}ms / {worst(c[5])*1000:.0f}ms | {med(c[6]):.2f}ms | {med(c[7]):.1f} |")

if flight:
    print("\n### Flight over cold-loading Zürich land (120 frames @ 60 Hz, median / worst)")
    print("| Build | p50 | p95 | p99 | max |")
    print("|---|---:|---:|---:|---:|")
    for lbl in [base_lbl, new_lbl]:
        rs = flight[lbl]
        if not rs: continue
        c = list(zip(*rs))
        print(f"| {lbl} | {med(c[0]):.2f} / {worst(c[0]):.2f}ms | {med(c[1]):.2f} / {worst(c[1]):.2f}ms | {med(c[2]):.2f} / {worst(c[2]):.2f}ms | {med(c[3]):.2f} / {worst(c[3]):.2f}ms |")
PY

cat "$SUMMARY"
echo ""
echo "=== STAGE BREAKDOWN: base ($BASE_SHORT) ==="
cat "$BD_BASE"
echo ""
echo "=== STAGE BREAKDOWN: $NEW_LABEL ($NEW_SHORT) ==="
cat "$BD_NEW"
