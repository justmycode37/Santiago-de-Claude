#!/usr/bin/env bash
# Swiss gate: build an engine from <commit>, build fresh Swiss caches from the shared
# raw inputs, start it on a free port >= 8110, run same.py against the reference engine
# (main @ 31b4cd9f on 127.0.0.1:8101) in 3 alternating passes, measure memory, start time,
# latency, build peak/time, and cache sizes/diffs. Exits 0 only on PASS.
#
# Run inside WSL (Ubuntu). Never touches ~/dach/ch-main, ~/dach/src-main, or raw inputs.
set -euo pipefail

export PATH="$HOME/.cargo/bin:$PATH"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../../.." && pwd)"

COMMIT=""
WORK_ROOT="${KANTE_GATE_WORK:-$HOME/dach/j}"
TARGET_DIR="${KANTE_GATE_TARGET:-$HOME/dach/j/target}"
REF_URL="${KANTE_REF_URL:-http://127.0.0.1:8101}"
REF_DIR="${KANTE_REF_DIR:-$HOME/dach/ch-main}"
RAW_DIR="${KANTE_CH_RAW:-/mnt/c/Users/samue/dach-data/ch/raw}"
VENV_PY="${KANTE_VENV_PY:-$HOME/dach/venv/bin/python}"
PORT=""
IDLE_SECS=75
RUNS=3
REUSE_CACHES=0
KEEP_RUNS=2

usage() {
    cat <<EOF
Usage: $0 <commit> [options]

Options:
  --repo DIR          Git repository root (default: auto from script path)
  --work-root DIR     Base WSL working dir (default: ~/dach/j)
  --ref-url URL       Reference engine URL (default: http://127.0.0.1:8101)
  --ref-dir DIR       Reference data dir (default: ~/dach/ch-main)
  --raw-dir DIR       Shared Swiss raw inputs (default: /mnt/c/Users/samue/dach-data/ch/raw)
  --port PORT         Candidate port >= 8110 (default: auto free port)
  --runs N            Alternating same.py runs for best-of-N latency (default: 3)
  --idle-secs N       Seconds to wait after request set for idle RSS (default: 75)
  --reuse-caches      Reuse existing built/ in this commit's work dir (for re-measuring)
  --keep-runs N       Keep at most N Swiss cache sets under work-root/runs (default: 2)
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        -h|--help) usage; exit 0 ;;
        --repo) REPO_ROOT="$2"; shift 2 ;;
        --work-root) WORK_ROOT="$2"; shift 2 ;;
        --ref-url) REF_URL="$2"; shift 2 ;;
        --ref-dir) REF_DIR="$2"; shift 2 ;;
        --raw-dir) RAW_DIR="$2"; shift 2 ;;
        --port) PORT="$2"; shift 2 ;;
        --runs) RUNS="$2"; shift 2 ;;
        --idle-secs) IDLE_SECS="$2"; shift 2 ;;
        --reuse-caches) REUSE_CACHES=1; shift ;;
        --keep-runs) KEEP_RUNS="$2"; shift 2 ;;
        -*) echo "Unknown option: $1" >&2; usage >&2; exit 2 ;;
        *)
            if [[ -z "$COMMIT" ]]; then COMMIT="$1"; shift
            else echo "Unexpected arg: $1" >&2; exit 2; fi
            ;;
    esac
done

if [[ -z "$COMMIT" ]]; then
    usage >&2
    exit 2
fi

# Resolve git command: native git on Linux ext4 clones, git.exe on Windows /mnt/c worktrees.
git_cmd() {
    if git -C "$REPO_ROOT" rev-parse --git-dir >/dev/null 2>&1; then
        git -C "$REPO_ROOT" "$@"
    elif command -v git.exe >/dev/null 2>&1; then
        local win_repo
        win_repo="$(wslpath -w "$REPO_ROOT")"
        git.exe -C "$win_repo" "$@" | tr -d '\r'
    else
        echo "ERROR: neither git nor git.exe can read $REPO_ROOT" >&2
        exit 1
    fi
}

git_archive_tar() {
    local sha="$1"
    if git -C "$REPO_ROOT" rev-parse --git-dir >/dev/null 2>&1; then
        git -C "$REPO_ROOT" archive --format=tar "$sha" kante deploy
    else
        local win_repo
        win_repo="$(wslpath -w "$REPO_ROOT")"
        git.exe -C "$win_repo" archive --format=tar "$sha" kante deploy
    fi
}

FULL_SHA="$(git_cmd rev-parse "${COMMIT}^{commit}")"
SHORT_SHA="$(git_cmd rev-parse --short "$FULL_SHA")"
STAMP="$(date -u +%Y%m%dT%H%M%SZ)"
WORK="$WORK_ROOT/runs/${SHORT_SHA}"

echo "=== Swiss Gate for $SHORT_SHA ($FULL_SHA) at $STAMP ==="
echo "Host state:"
df -h / /mnt/c | awk 'NR==1 || /\/$/ || /\/mnt\/c$/'
free -g | awk 'NR<=2'
echo "loadavg: $(cat /proc/loadavg)"

# 1. Verify reference engine is up and find its PID
ref_code="$(curl -s -o /dev/null -w '%{http_code}' -X POST \
    -H 'Content-Type: application/grpc-web+proto' -H 'X-Grpc-Web: 1' \
    --data-binary $'\x00\x00\x00\x00\x00' "$REF_URL/kante.v1.Engine/GetMeta" || true)"
if [[ "$ref_code" != "200" ]]; then
    echo "ERROR: Reference engine at $REF_URL returned HTTP $ref_code (expected 200)." >&2
    echo "Start it with: wsl -d Ubuntu -- bash /mnt/c/Users/samue/dach-data/scripts/start-reference.sh" >&2
    exit 1
fi
REF_PID="$(pgrep -f "kante serve.*--port 8101" | head -n 1 || true)"
if [[ -z "$REF_PID" ]]; then
    REF_PID="$(pgrep -f "kante serve.*ch-main" | head -n 1 || true)"
fi
echo "Reference engine OK at $REF_URL (PID=${REF_PID:-unknown})"

# 1b. Verify origin/main has not drifted in kante/ since the reference engine commit (31b4cd9f)
REF_MAIN_SHA="${KANTE_REF_MAIN_SHA:-31b4cd9f}"
if git_cmd rev-parse --verify "${REF_MAIN_SHA}^{commit}" >/dev/null 2>&1 && git_cmd rev-parse --verify "origin/main^{commit}" >/dev/null 2>&1; then
    main_kante_diff="$(git_cmd diff --stat "$REF_MAIN_SHA" origin/main -- kante || true)"
    if [[ -n "$main_kante_diff" ]]; then
        echo "WARNING: origin/main moved in kante/ since reference $REF_MAIN_SHA:" >&2
        echo "$main_kante_diff" >&2
        if [[ "${KANTE_ALLOW_MAIN_DRIFT:-0}" != "1" ]]; then
            echo "ERROR: rebuild the reference engine from origin/main before running the Swiss gate (or set KANTE_ALLOW_MAIN_DRIFT=1)." >&2
            exit 1
        fi
    else
        echo "Reference parity check: git diff $REF_MAIN_SHA origin/main -- kante is empty (reference still exact)."
    fi
fi

# 2. Enforce cache-set budget under $WORK_ROOT/runs (keep at most KEEP_RUNS built dirs besides this one)
mkdir -p "$WORK_ROOT/runs" "$TARGET_DIR"
prune_old_caches() {
    local existing=()
    while IFS= read -r d; do
        [[ -n "$d" ]] && existing+=("$d")
    done < <(find "$WORK_ROOT/runs" -maxdepth 2 -mindepth 2 -type d -name built -printf '%T@ %h\n' 2>/dev/null | sort -rn | awk '{print $2}')
    local kept=0
    for d in "${existing[@]}"; do
        if [[ "$d" == "$WORK/data" ]]; then
            continue
        fi
        kept=$((kept + 1))
        if (( kept >= KEEP_RUNS )); then
            echo "Pruning old cache set to respect disk budget: $d/built"
            rm -rf "$d/built"
        fi
    done
}
prune_old_caches

# 3-4. Extract commit sources cleanly into ext4 and build candidate binary
mkdir -p "$WORK"
BIN="$WORK/kante"
if [[ "$REUSE_CACHES" -eq 1 && -x "$BIN" && -f "$WORK/SHA" && "$(cat "$WORK/SHA")" == "$FULL_SHA" ]]; then
    echo "Reusing existing binary for $SHORT_SHA: $BIN (--reuse-caches)"
else
    rm -rf "$WORK/src"
    mkdir -p "$WORK/src"
    echo "Extracting $SHORT_SHA (kante, deploy) into $WORK/src ..."
    git_archive_tar "$FULL_SHA" | tar -x -C "$WORK/src"

    echo "Building kante-server ($SHORT_SHA) with CARGO_TARGET_DIR=$TARGET_DIR ..."
    (
        cd "$WORK/src/kante/engine"
        CARGO_TARGET_DIR="$TARGET_DIR" \
        KANTE_COMMIT="$SHORT_SHA" \
        /usr/bin/time -v cargo build --release --locked -p kante-server
    ) > "$WORK/cargo.log" 2>&1 || {
        echo "ERROR: cargo build failed; tail of $WORK/cargo.log:" >&2
        tail -n 40 "$WORK/cargo.log" >&2
        exit 1
    }
    cp "$TARGET_DIR/release/kante" "$BIN"
    echo "$FULL_SHA" > "$WORK/SHA"
    echo "Binary built: $BIN"
fi

# 5. Build fresh Swiss caches (never reusing another commit's caches)
if [[ "$REUSE_CACHES" -eq 0 || ! -d "$WORK/data/built" ]]; then
    rm -rf "$WORK/data"
    mkdir -p "$WORK/data"
    ln -sfn "$RAW_DIR" "$WORK/data/raw"
    echo "Building fresh Swiss caches into $WORK/data/built (takes ~25 min) ..."
    KANTE_MEM=1 /usr/bin/time -v "$BIN" build --data "$WORK/data" > "$WORK/build.log" 2>&1 || {
        echo "ERROR: kante build failed; tail of $WORK/build.log:" >&2
        tail -n 50 "$WORK/build.log" >&2
        exit 1
    }
    echo "Cache build finished."
else
    echo "Reusing existing caches in $WORK/data/built (--reuse-caches)"
fi

# 5b. Measure incremental timetable-only rebuild (must not reopen map files)
if [[ ! -f "$WORK/build-incr.log" ]]; then
    echo "Measuring incremental timetable-only rebuild ..."
    {
        KANTE_MEM=1 "$BIN" build --data "$WORK/data" --only timetable --force
        KANTE_MEM=1 /usr/bin/time -v "$BIN" build --data "$WORK/data"
    } > "$WORK/build-incr.log" 2>&1 || {
        echo "WARNING: incremental rebuild failed (see $WORK/build-incr.log)" >&2
    }
fi

# 6. Pick a free port >= 8110 (skipping 8137, 8141 and anything listening)
if [[ -z "$PORT" ]]; then
    PORT="$("$VENV_PY" - <<'PY'
import socket, subprocess
used = {8101, 8137, 8141}
out = subprocess.check_output(['ss', '-ltn'], text=True)
for line in out.splitlines():
    for tok in line.split():
        if ':' in tok:
            p = tok.rsplit(':', 1)[-1]
            if p.isdigit():
                used.add(int(p))
for port in range(8110, 8299):
    if port in used:
        continue
    s = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    try:
        s.bind(('127.0.0.1', port))
        print(port)
        break
    except OSError:
        pass
    finally:
        s.close()
PY
)"
fi
if [[ -z "$PORT" ]]; then
    echo "ERROR: could not find a free port >= 8110" >&2
    exit 1
fi
CAND_URL="http://127.0.0.1:$PORT"

# 7. Start candidate engine and ensure cleanup on exit
CAND_PID=""
REF_ORIG_CPUS=""
cleanup() {
    if [[ -n "$REF_PID" && -n "$REF_ORIG_CPUS" ]] && kill -0 "$REF_PID" 2>/dev/null; then
        taskset -pc "$REF_ORIG_CPUS" "$REF_PID" >/dev/null 2>&1 || true
    fi
    if [[ -n "$CAND_PID" ]] && kill -0 "$CAND_PID" 2>/dev/null; then
        kill "$CAND_PID" 2>/dev/null || true
        wait "$CAND_PID" 2>/dev/null || true
    fi
}
trap cleanup EXIT

echo "Starting candidate engine on $CAND_URL ..."
KANTE_MEM=1 "$BIN" serve --data "$WORK/data" --port "$PORT" --app none > "$WORK/serve.log" 2>&1 < /dev/null &
CAND_PID=$!

# Wait for HTTP 200 on GetMeta
ready=0
for _ in $(seq 1 120); do
    if ! kill -0 "$CAND_PID" 2>/dev/null; then
        echo "ERROR: candidate engine exited early; serve.log:" >&2
        cat "$WORK/serve.log" >&2
        exit 1
    fi
    code="$(curl -s -o /dev/null -w '%{http_code}' -X POST \
        -H 'Content-Type: application/grpc-web+proto' -H 'X-Grpc-Web: 1' \
        --data-binary $'\x00\x00\x00\x00\x00' "$CAND_URL/kante.v1.Engine/GetMeta" || true)"
    if [[ "$code" == "200" ]]; then
        ready=1
        break
    fi
    sleep 0.5
done
if [[ "$ready" -ne 1 ]]; then
    echo "ERROR: candidate engine did not become ready within 60s" >&2
    cat "$WORK/serve.log" >&2
    exit 1
fi

# Wait up to 30s for background warmup (`warm:`) to settle so start RSS matches steady post-start
for _ in $(seq 1 60); do
    if grep -q '^warm:' "$WORK/serve.log" 2>/dev/null; then
        sleep 1
        break
    fi
    sleep 0.5
done

cat "/proc/$CAND_PID/status" > "$WORK/mem-cand-start.txt" 2>/dev/null || true
if [[ -n "$REF_PID" ]]; then
    cat "/proc/$REF_PID/status" > "$WORK/mem-ref-before.txt" 2>/dev/null || true
fi

# 8. Run paired interleaved same.py passes (A, B, B, A ...) with ref and cand pinned to disjoint CPU sets
SAME_PY="$REPO_ROOT/kante/tools/compare/same.py"
REQS="$REPO_ROOT/kante/tools/compare/same-requests.jsonl"
RUNS_JSON="$WORK/runs.json"
echo "[]" > "$RUNS_JSON"

NCPUS="$(nproc 2>/dev/null || echo 1)"
PIN_A=""
PIN_B=""
if (( NCPUS >= 4 )) && command -v taskset >/dev/null 2>&1; then
    HALF=$(( NCPUS / 2 ))
    PIN_A="0-$((HALF - 1))"
    PIN_B="${HALF}-$((NCPUS - 1))"
    if [[ -n "$REF_PID" ]] && kill -0 "$REF_PID" 2>/dev/null; then
        REF_ORIG_CPUS="$(taskset -cp "$REF_PID" 2>/dev/null | awk -F': ' '{print $2}' || true)"
    fi
fi

pin_engines() {
    local ref_cpus="$1" cand_cpus="$2"
    if [[ -n "$ref_cpus" && -n "$cand_cpus" ]]; then
        [[ -n "$REF_PID" ]] && taskset -pc "$ref_cpus" "$REF_PID" >/dev/null 2>&1 || true
        [[ -n "$CAND_PID" ]] && taskset -pc "$cand_cpus" "$CAND_PID" >/dev/null 2>&1 || true
    fi
}

pin_engines "$PIN_A" "$PIN_B"
echo "Warming both engines equally before paired latency occasions (fast methods + 10 Plan requests) ..."
"$VENV_PY" -B "$SAME_PY" \
    --a "$REF_URL" --b "$CAND_URL" \
    --requests "$REQS" \
    --out "$WORK/warmup-fast" \
    --only GetMeta,Search,Reverse,PlanWalk,Reach,Departures,Due,GetTrip,Vehicles,Identify,Match \
    --interleaved --ignore-build >/dev/null 2>&1 || true
"$VENV_PY" - "$REQS" "$WORK/warmup-plans.jsonl" <<'PY'
import json, sys
out = []
with open(sys.argv[1], encoding='utf-8') as f:
    for line in f:
        r = json.loads(line)
        if r['method'] == 'Plan':
            out.append(line)
            if len(out) >= 15:
                break
open(sys.argv[2], 'w', encoding='utf-8').writelines(out)
PY
"$VENV_PY" -B "$SAME_PY" \
    --a "$REF_URL" --b "$CAND_URL" \
    --requests "$WORK/warmup-plans.jsonl" \
    --out "$WORK/warmup-plan" \
    --interleaved --ignore-build >/dev/null 2>&1 || true

for run in $(seq 1 "$RUNS"); do
    out_dir="$WORK/same-run-$run"
    rm -rf "$out_dir"
    if (( run > 1 )); then
        sleep 10
    fi
    # Swap disjoint CPU halves on even runs to cancel any core/cache asymmetry
    if (( run % 2 == 1 )); then
        ref_cpus="$PIN_A"; cand_cpus="$PIN_B"
    else
        ref_cpus="$PIN_B"; cand_cpus="$PIN_A"
    fi
    pin_engines "$ref_cpus" "$cand_cpus"
    load_before="$(cat /proc/loadavg)"
    uptime_before="$(uptime)"
    echo "Running paired interleaved same.py occasion $run/$RUNS (ref=$REF_URL [cpus ${ref_cpus:-all}] vs cand=$CAND_URL [cpus ${cand_cpus:-all}]) [$uptime_before] ..."
    set +e
    "$VENV_PY" -B "$SAME_PY" \
        --a "$REF_URL" --b "$CAND_URL" \
        --requests "$REQS" \
        --out "$out_dir" \
        --interleaved \
        --ignore-build > "$out_dir.log" 2>&1
    rc=$?
    set -e
    load_after="$(cat /proc/loadavg)"
    echo "  occasion $run finished (exit $rc, load: $load_after)"
    "$VENV_PY" - "$RUNS_JSON" "$run" "$out_dir/summary.json" "$out_dir/diffs.jsonl" "$load_before" "$load_after" "${ref_cpus:-all}" "${cand_cpus:-all}" <<'PY'
import json, sys
p, run, summ, diffs, lb, la, rcpu, ccpu = sys.argv[1:]
arr = json.load(open(p, encoding='utf-8'))
arr.append({
    'run': int(run),
    'swapped': False,
    'interleaved': True,
    'ref_cpus': rcpu,
    'cand_cpus': ccpu,
    'summary': summ,
    'diffs': diffs,
    'load_before': lb,
    'load_after': la,
})
json.dump(arr, open(p, 'w', encoding='utf-8'), indent=2)
PY
done
if [[ -n "$REF_PID" && -n "$REF_ORIG_CPUS" ]] && kill -0 "$REF_PID" 2>/dev/null; then
    taskset -pc "$REF_ORIG_CPUS" "$REF_PID" >/dev/null 2>&1 || true
    REF_ORIG_CPUS=""
fi

# Snapshot RSS right after request set
cat "/proc/$CAND_PID/status" > "$WORK/mem-cand-after.txt" 2>/dev/null || true
if [[ -n "$REF_PID" ]]; then
    cat "/proc/$REF_PID/status" > "$WORK/mem-ref-after.txt" 2>/dev/null || true
fi

# Wait for idle memory (pool eviction at 60s + margin)
if (( IDLE_SECS > 0 )); then
    echo "Waiting ${IDLE_SECS}s for idle memory measurement ..."
    sleep "$IDLE_SECS"
fi
cat "/proc/$CAND_PID/status" > "$WORK/mem-cand-idle.txt" 2>/dev/null || true
if [[ -n "$REF_PID" ]]; then
    cat "/proc/$REF_PID/status" > "$WORK/mem-ref-idle.txt" 2>/dev/null || true
fi

# 8b. Cold-start first-request latency & post-first-Plan private RSS (guards against start-up deferral)
REF_BIN="$HOME/dach/src-main/kante/engine/target/release/kante"
if [[ -x "$REF_BIN" && -f "$SCRIPT_DIR/cold_first_req.py" ]]; then
    echo "Measuring cold-start first-request latency & post-first-Plan RSS (ref vs cand) ..."
    "$VENV_PY" -B "$SCRIPT_DIR/cold_first_req.py" \
        --ref-bin "$REF_BIN" --ref-data "$REF_DIR" \
        --cand-bin "$BIN" --cand-data "$WORK/data" \
        --requests "$REQS" \
        --ref-cpus "${PIN_A:-0-7}" --cand-cpus "${PIN_B:-8-15}" \
        --out "$WORK/cold-first.json" || echo "WARNING: cold_first_req.py failed" >&2
fi

# 9. Generate report and decide PASS/FAIL
set +e
"$VENV_PY" -B "$SCRIPT_DIR/gate_report.py" \
    --commit "$SHORT_SHA" \
    --work "$WORK" \
    --ref-url "$REF_URL" \
    --cand-url "$CAND_URL" \
    --ref-dir "$REF_DIR" \
    --cand-dir "$WORK/data" \
    --runs-json "$RUNS_JSON" \
    --out "$WORK/gate-report.json"
gate_rc=$?
set -e

echo "Full JSON report: $WORK/gate-report.json"
exit "$gate_rc"
