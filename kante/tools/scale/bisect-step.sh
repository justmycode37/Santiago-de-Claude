#!/usr/bin/env bash
# Fast Swiss-gate bisection helper: test a commit against the reference engine on a
# subset of RPC methods (--only Plan,Search,...) by symlinking unchanged caches from
# a base data dir and rebuilding only the specified build steps (--build-only ...).
#
# Use ONLY for bisecting a regression already found by the full `swiss-gate.sh` run;
# never use this to declare a Swiss gate PASS (full gate builds all caches fresh).
set -euo pipefail

export PATH="$HOME/.cargo/bin:$PATH"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../../.." && pwd)"

COMMIT=""
BASE_BUILT="$HOME/dach/ch-main/built"
RAW_DIR="/mnt/c/Users/samue/dach-data/ch/raw"
REF_URL="http://127.0.0.1:8101"
TARGET_DIR="$HOME/dach/j/target"
WORK_ROOT="$HOME/dach/j/bisect"
VENV_PY="$HOME/dach/venv/bin/python"
BUILD_ONLY=""
METHODS=""

usage() {
    cat <<EOF
Usage: $0 <commit> --methods <M1,M2> [--build-only <step1,step2>] [--base-built DIR]

Exits 0 if 0 differences on --methods, 1 if differences exist, 125 on build error (git bisect compatible).
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        -h|--help) usage; exit 0 ;;
        --methods) METHODS="$2"; shift 2 ;;
        --build-only) BUILD_ONLY="$2"; shift 2 ;;
        --base-built) BASE_BUILT="$2"; shift 2 ;;
        --target-dir) TARGET_DIR="$2"; shift 2 ;;
        *)
            if [[ -z "$COMMIT" ]]; then COMMIT="$1"; shift
            else echo "Unexpected arg: $1" >&2; exit 2; fi
            ;;
    esac
done

[[ -n "$COMMIT" && -n "$METHODS" ]] || { usage >&2; exit 2; }

git_cmd() {
    if git -C "$REPO_ROOT" rev-parse --git-dir >/dev/null 2>&1; then
        git -C "$REPO_ROOT" "$@"
    else
        git.exe -C "$(wslpath -w "$REPO_ROOT")" "$@" | tr -d '\r'
    fi
}

git_archive_tar() {
    if git -C "$REPO_ROOT" rev-parse --git-dir >/dev/null 2>&1; then
        git -C "$REPO_ROOT" archive --format=tar "$1" kante deploy
    else
        git.exe -C "$(wslpath -w "$REPO_ROOT")" archive --format=tar "$1" kante deploy
    fi
}

FULL_SHA="$(git_cmd rev-parse "${COMMIT}^{commit}")"
SHORT_SHA="$(git_cmd rev-parse --short "$FULL_SHA")"
WORK="$WORK_ROOT/$SHORT_SHA"
mkdir -p "$WORK" "$TARGET_DIR"

rm -rf "$WORK/src" && mkdir -p "$WORK/src"
git_archive_tar "$FULL_SHA" | tar -x -C "$WORK/src"

echo "[bisect $SHORT_SHA] building kante-server ..."
(
    cd "$WORK/src/kante/engine"
    CARGO_TARGET_DIR="$TARGET_DIR" cargo build --release --locked -p kante-server
) > "$WORK/cargo.log" 2>&1 || {
    echo "[bisect $SHORT_SHA] cargo build failed" >&2
    tail -n 20 "$WORK/cargo.log" >&2
    exit 125
}
BIN="$WORK/kante"
cp "$TARGET_DIR/release/kante" "$BIN"

rm -rf "$WORK/data"
mkdir -p "$WORK/data/built"
ln -sfn "$RAW_DIR" "$WORK/data/raw"
# Hardlink or copy base caches so unchanged steps stay fresh and manifest can be updated safely
cp -a "$BASE_BUILT/manifest.json" "$WORK/data/built/manifest.json" 2>/dev/null || true
for f in "$BASE_BUILT"/*.bin; do
    [[ -f "$f" ]] || continue
    ln -sf "$f" "$WORK/data/built/$(basename "$f")"
done

if [[ -n "$BUILD_ONLY" ]]; then
    echo "[bisect $SHORT_SHA] rebuilding steps: $BUILD_ONLY ..."
    "$BIN" build --data "$WORK/data" --only "$BUILD_ONLY" --force > "$WORK/build.log" 2>&1 || {
        echo "[bisect $SHORT_SHA] kante build --only $BUILD_ONLY failed" >&2
        tail -n 30 "$WORK/build.log" >&2
        exit 125
    }
fi

PORT="$("$VENV_PY" - <<'PY'
import socket, subprocess
used = {8101, 8137, 8141}
for line in subprocess.check_output(['ss', '-ltn'], text=True).splitlines():
    for tok in line.split():
        if ':' in tok and tok.rsplit(':', 1)[-1].isdigit():
            used.add(int(tok.rsplit(':', 1)[-1]))
for p in range(8160, 8299):
    if p in used: continue
    s = socket.socket()
    try:
        s.bind(('127.0.0.1', p)); print(p); break
    except OSError: pass
    finally: s.close()
PY
)"

PID=""
cleanup() { [[ -n "$PID" ]] && kill "$PID" 2>/dev/null && wait "$PID" 2>/dev/null || true; }
trap cleanup EXIT

"$BIN" serve --data "$WORK/data" --port "$PORT" --app none > "$WORK/serve.log" 2>&1 < /dev/null &
PID=$!
for _ in $(seq 1 120); do
    kill -0 "$PID" 2>/dev/null || { cat "$WORK/serve.log" >&2; exit 125; }
    code="$(curl -s -o /dev/null -w '%{http_code}' -X POST \
        -H 'Content-Type: application/grpc-web+proto' -H 'X-Grpc-Web: 1' \
        --data-binary $'\x00\x00\x00\x00\x00' "http://127.0.0.1:$PORT/kante.v1.Engine/GetMeta" || true)"
    [[ "$code" == "200" ]] && break
    sleep 0.5
done

echo "[bisect $SHORT_SHA] running same.py --only $METHODS ..."
"$VENV_PY" -B "$REPO_ROOT/kante/tools/compare/same.py" \
    --a "$REF_URL" --b "http://127.0.0.1:$PORT" \
    --requests "$REPO_ROOT/kante/tools/compare/same-requests.jsonl" \
    --only "$METHODS" \
    --out "$WORK/cmp" \
    --ignore-build
