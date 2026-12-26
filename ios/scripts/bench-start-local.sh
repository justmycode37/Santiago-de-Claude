#!/usr/bin/env bash
# Runs the exact same Release-build iOS Simulator A/B launch & map-open benchmark locally
# (Base ref vs current HEAD), cleanly separated into:
#   Phase 1 (--build-only): builds BOTH Release simulator .app bundles first (removing
#                           DerivedData intermediates afterward to keep disk free).
#   Phase 2 (--measure-only): boots a fresh simulator and runs alternating A/B Warm, Cold,
#                             Early-Map-Tap, and bundle audit (~7–12 min on a quiet Mac),
#                             writing per-part JSON + Markdown reports after each part.
#
# Usage:
#   ios/scripts/bench-start-local.sh                           # build both, then measure (~12 min on a quiet Mac)
#   ios/scripts/bench-start-local.sh --build-only              # build Base + HEAD Release .apps only
#   ios/scripts/bench-start-local.sh --measure-only            # measure prebuilt .apps in --out (zero compile load)
#   ios/scripts/bench-start-local.sh --base 3203a9ea2 --rounds 10 --early-rounds 5 --out /tmp/santiago-bench-start
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
BASE_REF="native-ios-dev"
ROUNDS=10
EARLY_ROUNDS=5
OUT_DIR="/tmp/santiago-bench-start"
DO_BUILD=1
DO_BUILD_BASE=1
DO_MEASURE=1
KEEP_DD=0
FAST_BUILD=0
MAP_TAPS=""
MAP_TAP_ROUNDS=3
V12_MODE=0
SMOKE_COLD_1S=0
MIN_FREE_GB=14
WAIT_QUIET_MAX=600
QUIET_LOAD=5.0
MAX_NOISE_RETRIES=5

while [[ $# -gt 0 ]]; do
  case "$1" in
    --base) BASE_REF="$2"; shift 2 ;;
    --rounds) ROUNDS="$2"; shift 2 ;;
    --early-rounds) EARLY_ROUNDS="$2"; shift 2 ;;
    --out) OUT_DIR="$2"; shift 2 ;;
    --build-only) DO_BUILD=1; DO_MEASURE=0; shift ;;
    --head-only) DO_BUILD=1; DO_BUILD_BASE=0; DO_MEASURE=0; shift ;;
    --measure-only) DO_BUILD=0; DO_MEASURE=1; shift ;;
    --wait-quiet-max) WAIT_QUIET_MAX="$2"; shift 2 ;;
    --no-wait-quiet) WAIT_QUIET_MAX=0; shift ;;
    --max-noise-retries) MAX_NOISE_RETRIES="$2"; shift 2 ;;
    --map-taps) MAP_TAPS="$2"; shift 2 ;;
    --map-tap-rounds) MAP_TAP_ROUNDS="$2"; shift 2 ;;
    --v12) V12_MODE=1; shift ;;
    --smoke-cold-1s) SMOKE_COLD_1S=1; shift ;;
    --fast) FAST_BUILD=1; shift ;;
    --keep-dd) KEEP_DD=1; shift ;;
    -h|--help)
      sed -n '2,15p' "$0"
      exit 0 ;;
    *) echo "Unknown option: $1" >&2; exit 2 ;;
  esac
done

APP_BASE="$OUT_DIR/apps/Base-$BASE_REF.app"
APP_HEAD="$OUT_DIR/apps/HEAD.app"
STATE_DIR="$OUT_DIR/state"
BASE_WT="$OUT_DIR/base-src"
SIM_ID=""

cleanup() {
  if [[ -n "$SIM_ID" ]]; then
    xcrun simctl shutdown "$SIM_ID" >/dev/null 2>&1 || true
    xcrun simctl delete "$SIM_ID" >/dev/null 2>&1 || true
  fi
  if [[ -d "$BASE_WT" ]]; then
    git -C "$REPO_ROOT" worktree remove --force "$BASE_WT" >/dev/null 2>&1 || rm -rf "$BASE_WT"
  fi
}
trap cleanup EXIT

check_disk_space() {
  local free_kb
  free_kb=$(df -k "$OUT_DIR" | awk 'NR==2 {print $4}')
  local free_gb=$((free_kb / 1024 / 1024))
  echo "Free disk space: ${free_gb} GB (minimum required before build: ${MIN_FREE_GB} GB)"
  if (( free_gb < MIN_FREE_GB )); then
    echo "ERROR: Less than ${MIN_FREE_GB} GB free on disk (${free_gb} GB). Free space before building." >&2
    exit 1
  fi
}

find_source_packages() {
  local candidate
  for candidate in "${SANTIAGO_DERIVED:-}/SourcePackages" "$OUT_DIR/SourcePackages"; do
    if [[ -n "$candidate" && -d "$candidate/checkouts" ]]; then
      echo "$candidate"
      return 0
    fi
  done
  while IFS= read -r candidate; do
    if [[ -n "$candidate" && -d "$candidate/checkouts" ]]; then
      echo "$candidate"
      return 0
    fi
  done < <(ls -td "$HOME/Library/Developer/Xcode/DerivedData"/Santiago-*/SourcePackages 2>/dev/null || true)
  return 1
}

build_one() {
  local label="$1" project="$2" dd="$3" dst_app="$4" log_file="$5"
  echo "=== Building Release ($label) ==="
  if (( KEEP_DD == 0 )); then
    rm -rf "$dd/Build"
  fi
  mkdir -p "$dd" "$(dirname "$dst_app")"
  local locks="${TMPDIR:-/tmp}/santiago-ios-locks"
  mkdir -p "$locks"
  local sp_arg=()
  if sp=$(find_source_packages); then
    sp_arg=(-clonedSourcePackagesDirPath "$sp")
    echo "Reusing SwiftPM SourcePackages from $sp"
  else
    mkdir -p "$OUT_DIR/SourcePackages"
    sp_arg=(-clonedSourcePackagesDirPath "$OUT_DIR/SourcePackages")
  fi
  local fast_args=()
  if (( FAST_BUILD == 1 )); then
    fast_args=(SWIFT_COMPILATION_MODE=incremental)
    echo "Fast iteration build: SWIFT_COMPILATION_MODE=incremental"
  fi
  set -o pipefail
  lockf -k "$locks/build" xcodebuild -project "$project" -scheme Santiago -configuration Release \
    -derivedDataPath "$dd" "${sp_arg[@]}" -jobs 8 \
    -destination 'generic/platform=iOS Simulator' \
    ARCHS=arm64 ONLY_ACTIVE_ARCH=YES CODE_SIGNING_ALLOWED=YES \
    COMPILER_INDEX_STORE_ENABLE=NO DEBUG_INFORMATION_FORMAT=dwarf \
    ${fast_args[@]+"${fast_args[@]}"} \
    'SWIFT_ACTIVE_COMPILATION_CONDITIONS=$(inherited) SANTIAGO_START_BENCH' build > "$log_file" 2>&1 \
    || { { grep -E "error:" "$log_file" || true; } | sort -u | sed -n '1,60p' >&2; exit 1; }
  { grep -E "\.swift.*warning:" "$log_file" || true; } | sort -u | sed -n '1,20p'
  rm -rf "$dst_app"
  cp -R "$dd/Build/Products/Release-iphonesimulator/Santiago.app" "$dst_app"
  echo "Built $label -> $dst_app"
}

mkdir -p "$OUT_DIR/apps" "$STATE_DIR"

if (( DO_BUILD == 1 )); then
  check_disk_space
  t_build_start=$(date +%s)

  # 1) Build HEAD Release
  build_one "HEAD ($(git -C "$REPO_ROOT" rev-parse --short HEAD))" \
    "$REPO_ROOT/ios/Santiago.xcodeproj" \
    "$OUT_DIR/dd-head" \
    "$APP_HEAD" \
    "$OUT_DIR/build-head.txt"
  if (( KEEP_DD == 0 )); then
    rm -rf "$OUT_DIR/dd-head"
  fi

  # 2) Build Base Release
  if (( DO_BUILD_BASE == 1 )); then
    rm -rf "$BASE_WT"
    git -C "$REPO_ROOT" worktree add --detach "$BASE_WT" "$BASE_REF"
    if [[ ! -f "$BASE_WT/ios/Santiago/App/StartBench.swift" ]]; then
      echo "Base $BASE_REF has no StartBench; cannot be measured." >&2
      exit 1
    fi
    build_one "Base ($BASE_REF)" \
      "$BASE_WT/ios/Santiago.xcodeproj" \
      "$OUT_DIR/dd-base" \
      "$APP_BASE" \
      "$OUT_DIR/build-base.txt"
    git -C "$REPO_ROOT" worktree remove --force "$BASE_WT" >/dev/null 2>&1 || rm -rf "$BASE_WT"
    if (( KEEP_DD == 0 )); then
      rm -rf "$OUT_DIR/dd-base"
    fi
  fi

  t_build_end=$(date +%s)
  echo "Both Release builds finished in $((t_build_end - t_build_start))s."
fi

if (( DO_MEASURE == 1 )); then
  [[ -d "$APP_BASE" ]] || { echo "ERROR: Missing base app at $APP_BASE (run without --measure-only first)" >&2; exit 1; }
  [[ -d "$APP_HEAD" ]] || { echo "ERROR: Missing HEAD app at $APP_HEAD (run without --measure-only first)" >&2; exit 1; }

  if (( WAIT_QUIET_MAX > 0 )); then
    echo "=== Waiting for quiet Mac (no xcodebuild/swift-frontend, 1-min load < $QUIET_LOAD, max ${WAIT_QUIET_MAX}s) ==="
    t_wait_start=$(date +%s)
    while true; do
      load1=$(python3 -c 'import os; print(f"{os.getloadavg()[0]:.2f}")')
      busy_proc=0
      if pgrep -x xcodebuild >/dev/null 2>&1 || pgrep -x swift-frontend >/dev/null 2>&1; then
        busy_proc=1
      fi
      load_ok=$(python3 -c "print(1 if float('$load1') < float('$QUIET_LOAD') else 0)")
      elapsed=$(( $(date +%s) - t_wait_start ))
      if (( busy_proc == 0 && load_ok == 1 )); then
        echo "Mac is quiet after ${elapsed}s (1-min load=$load1, no xcodebuild/swift-frontend)."
        break
      fi
      if (( elapsed >= WAIT_QUIET_MAX )); then
        echo "Proceeding after max wait ${elapsed}s (1-min load=$load1, foreign_build=$busy_proc)."
        break
      fi
      echo "  waiting (${elapsed}s/${WAIT_QUIET_MAX}s): load=$load1 foreign_build=$busy_proc"
      sleep 10
    done
  fi

  t_meas_start=$(date +%s)
  HEAD_LABEL="HEAD ($(git -C "$REPO_ROOT" rev-parse --short HEAD))"

  echo "=== Part 0: Bundle & Pre-Main Audit ==="
  python3 "$REPO_ROOT/ios/scripts/bench-start.py" --phase audit \
    --app-a "$APP_BASE" --label-a "$BASE_REF" \
    --app-b "$APP_HEAD" --label-b "$HEAD_LABEL" \
    --json-out "$OUT_DIR/bench-audit.json" --report-out "$OUT_DIR/bench-audit.md"

  echo "=== Booting clean iPhone 15 simulator ==="
  DEVICE=$(xcrun simctl list devicetypes | awk '
    match($0, /com\.apple\.CoreSimulator\.SimDeviceType\.iPhone-15\)/) {
      if (!exact) exact = substr($0, RSTART, RLENGTH - 1)
    }
    match($0, /com\.apple\.CoreSimulator\.SimDeviceType\.iPhone-[0-9]+(-Pro)?\)/) {
      fallback = substr($0, RSTART, RLENGTH - 1)
    }
    END { print (exact ? exact : fallback) }
  ')
  [[ -n "$DEVICE" ]] || { echo "ERROR: No iPhone simulator devicetype found" >&2; exit 1; }
  echo "Using simulator device type: $DEVICE"
  SIM_ID=$(xcrun simctl create "Santiago Local Bench" "$DEVICE")
  xcrun simctl boot "$SIM_ID"
  xcrun simctl bootstatus "$SIM_ID" >/dev/null
  xcrun simctl ui "$SIM_ID" appearance light >/dev/null 2>&1 || true
  xcrun simctl ui "$SIM_ID" content_size large >/dev/null 2>&1 || true
  xcrun simctl ui "$SIM_ID" increase_contrast disabled >/dev/null 2>&1 || true

  echo "=== Seeding warm state ==="
  rm -rf "$STATE_DIR" && mkdir -p "$STATE_DIR"
  python3 "$REPO_ROOT/ios/scripts/bench-start.py" --phase seed --sim "$SIM_ID" --state-dir "$STATE_DIR" \
    --app-a "$APP_BASE" --label-a "$BASE_REF" \
    --app-b "$APP_HEAD" --label-b "$HEAD_LABEL" \
    --json-out "$OUT_DIR/bench-seed.json"

  if (( SMOKE_COLD_1S == 1 )); then
    echo "=== Smoke Test: 1 round Cold Map-Tap (+1000 ms) A/B ==="
    python3 "$REPO_ROOT/ios/scripts/bench-start.py" --phase map-taps --sim "$SIM_ID" --state-dir "$STATE_DIR" \
      --app-a "$APP_BASE" --label-a "$BASE_REF" \
      --app-b "$APP_HEAD" --label-b "$HEAD_LABEL" \
      --rounds 1 --map-taps 1000 --map-tap-modes cold --max-noise-retries 0 \
      --json-out "$OUT_DIR/bench-smoke-cold-1s.json" --report-out "$OUT_DIR/bench-smoke-cold-1s.md"
    t_meas_end=$(date +%s)
    echo "Smoke test finished in $((t_meas_end - t_meas_start))s."
    exit 0
  fi

  if (( V12_MODE == 1 )); then
    echo "=== Deciding v12 Round (30 starts: cold +1/+2 s, Zürich & Lauterbrunnen +1.5 s, warm) ==="
    python3 "$REPO_ROOT/ios/scripts/bench-start.py" --phase v12 --sim "$SIM_ID" --state-dir "$STATE_DIR" \
      --app-a "$APP_BASE" --label-a "$BASE_REF" \
      --app-b "$APP_HEAD" --label-b "$HEAD_LABEL" \
      --max-noise-retries "$MAX_NOISE_RETRIES" \
      --json-out "$OUT_DIR/bench-v12.json" --report-out "$OUT_DIR/bench-v12.md"
    python3 "$REPO_ROOT/ios/scripts/bench-start.py" --phase combine \
      --label-a "$BASE_REF" --label-b "$HEAD_LABEL" \
      --combine "$OUT_DIR/bench-v12.json" "$OUT_DIR/bench-audit.json" \
      --report-out "$OUT_DIR/bench-start-report.md" --json-out "$OUT_DIR/bench-start-results.json"
    t_meas_end=$(date +%s)
    echo "Deciding v12 round finished in $((t_meas_end - t_meas_start))s."
    exit 0
  fi

  echo "=== Part 1: Warm Start A/B ($ROUNDS alternating rounds) ==="
  python3 "$REPO_ROOT/ios/scripts/bench-start.py" --phase warm --sim "$SIM_ID" --state-dir "$STATE_DIR" \
    --app-a "$APP_BASE" --label-a "$BASE_REF" \
    --app-b "$APP_HEAD" --label-b "$HEAD_LABEL" \
    --rounds "$ROUNDS" --max-noise-retries "$MAX_NOISE_RETRIES" \
    --json-out "$OUT_DIR/bench-warm.json" --report-out "$OUT_DIR/bench-warm.md"

  echo "=== Part 2: Cold Start A/B ($ROUNDS alternating rounds) ==="
  python3 "$REPO_ROOT/ios/scripts/bench-start.py" --phase cold --sim "$SIM_ID" --state-dir "$STATE_DIR" \
    --app-a "$APP_BASE" --label-a "$BASE_REF" \
    --app-b "$APP_HEAD" --label-b "$HEAD_LABEL" \
    --rounds "$ROUNDS" --max-noise-retries "$MAX_NOISE_RETRIES" \
    --json-out "$OUT_DIR/bench-cold.json" --report-out "$OUT_DIR/bench-cold.md"

  echo "=== Part 3: Warm Early-Map-Tap (+150 ms) A/B ($EARLY_ROUNDS alternating rounds) ==="
  python3 "$REPO_ROOT/ios/scripts/bench-start.py" --phase early-map --sim "$SIM_ID" --state-dir "$STATE_DIR" \
    --app-a "$APP_BASE" --label-a "$BASE_REF" \
    --app-b "$APP_HEAD" --label-b "$HEAD_LABEL" \
    --early-rounds "$EARLY_ROUNDS" --max-noise-retries "$MAX_NOISE_RETRIES" \
    --json-out "$OUT_DIR/bench-early-map.json" --report-out "$OUT_DIR/bench-early-map.md"

  COMBINE_PARTS=("$OUT_DIR/bench-warm.json" "$OUT_DIR/bench-cold.json" "$OUT_DIR/bench-early-map.json" "$OUT_DIR/bench-audit.json")
  if [[ -n "$MAP_TAPS" ]]; then
    echo "=== Part 4: Map-Tap Sweep ($MAP_TAPS ms, $MAP_TAP_ROUNDS rounds) ==="
    python3 "$REPO_ROOT/ios/scripts/bench-start.py" --phase map-taps --sim "$SIM_ID" --state-dir "$STATE_DIR" \
      --app-a "$APP_BASE" --label-a "$BASE_REF" \
      --app-b "$APP_HEAD" --label-b "$HEAD_LABEL" \
      --rounds "$MAP_TAP_ROUNDS" --map-taps "$MAP_TAPS" --max-noise-retries "$MAX_NOISE_RETRIES" \
      --json-out "$OUT_DIR/bench-map-taps.json" --report-out "$OUT_DIR/bench-map-taps.md"
    COMBINE_PARTS+=("$OUT_DIR/bench-map-taps.json")
  fi

  echo "=== Combining final report ==="
  python3 "$REPO_ROOT/ios/scripts/bench-start.py" --phase combine \
    --label-a "$BASE_REF" --label-b "$HEAD_LABEL" \
    --combine "${COMBINE_PARTS[@]}" \
    --report-out "$OUT_DIR/bench-start-report.md" --json-out "$OUT_DIR/bench-start-results.json"

  t_meas_end=$(date +%s)
  echo "Measurement finished in $((t_meas_end - t_meas_start))s."
  echo "Results written to:"
  echo "  $OUT_DIR/bench-start-report.md"
  echo "  $OUT_DIR/bench-start-results.json"
fi
