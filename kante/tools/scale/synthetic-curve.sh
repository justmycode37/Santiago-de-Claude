#!/usr/bin/env bash
# Synthetic scaling curve: replicate Switzerland k times (k = 1, 4, 8, 16) using
# kante-raptor's `raptor-query scale` helper (shifted non-overlapping copies, prefixed ids;
# walk graph and search stay single). Measures private memory, start time, per-query
# working memory (`scratch:` lines), lb_graph heap, and Swiss-request latency vs k.
#
# For k >= 8 (which can exceed 8 GB RAM before B/C's mmap indexes land), acquires the
# shared heavy lock (/mnt/c/Users/samue/dach-data/heavy.lock) and respects --mem-cap.
set -euo pipefail

export PATH="$HOME/.cargo/bin:$PATH"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../../.." && pwd)"

KS="1 4 8 16"
PAIRS=100
DATA_DIR="${KANTE_REF_DIR:-$HOME/dach/ch-main}"
TARGET_DIR="${KANTE_GATE_TARGET:-$HOME/dach/j/target}"
WORK_DIR="${KANTE_GATE_WORK:-$HOME/dach/j}/synthetic"
VENV_PY="${KANTE_VENV_PY:-$HOME/dach/venv/bin/python}"
HEAVY_LOCK="/mnt/c/Users/samue/dach-data/heavy.lock"
MEM_CAP=""
SRC_DIR=""

usage() {
    cat <<EOF
Usage: $0 [options]

Options:
  --src DIR        Path to kante/engine parent (default: repo root or copied ext4 src)
  --data DIR       Built Swiss data dir containing built/timetable.bin and built/links.bin
                   (default: ~/dach/ch-main)
  --ks "1 4 8 16"  Space-separated k values (default: "1 4 8 16")
  --pairs N        Swiss station pairs per k (default: 100)
  --out-dir DIR    Output dir for logs, JSON, and Markdown table (default: ~/dach/j/synthetic)
  --mem-cap SIZE   Optional systemd-run MemoryMax cap (e.g. 24G)
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        -h|--help) usage; exit 0 ;;
        --src) SRC_DIR="$2"; shift 2 ;;
        --data) DATA_DIR="$2"; shift 2 ;;
        --ks) KS="$2"; shift 2 ;;
        --pairs) PAIRS="$2"; shift 2 ;;
        --out-dir) WORK_DIR="$2"; shift 2 ;;
        --mem-cap) MEM_CAP="$2"; shift 2 ;;
        *) echo "Unknown option: $1" >&2; usage >&2; exit 2 ;;
    esac
done

mkdir -p "$WORK_DIR" "$TARGET_DIR"

if [[ -z "$SRC_DIR" ]]; then
    SRC_DIR="$REPO_ROOT"
fi

echo "Host state:"
df -h / /mnt/c | awk 'NR==1 || /\/$/ || /\/mnt\/c$/'
free -g | awk 'NR<=2'
echo "loadavg: $(cat /proc/loadavg)"

echo "Building raptor-query (CARGO_TARGET_DIR=$TARGET_DIR) ..."
(
    cd "$SRC_DIR/kante/engine"
    CARGO_TARGET_DIR="$TARGET_DIR" cargo build --release --locked -p kante-raptor --bin raptor-query
) > "$WORK_DIR/cargo.log" 2>&1 || {
    echo "ERROR: cargo build raptor-query failed:" >&2
    tail -n 30 "$WORK_DIR/cargo.log" >&2
    exit 1
}
BIN="$TARGET_DIR/release/raptor-query"
TT="$DATA_DIR/built/timetable.bin"
LINKS="$DATA_DIR/built/links.bin"

if [[ ! -f "$TT" ]]; then
    echo "ERROR: missing timetable $TT" >&2
    exit 1
fi

run_one() {
    local k="$1"
    local log="$WORK_DIR/k${k}.log"
    local cmd=("$BIN" --tt "$TT" --links "$LINKS" scale "$k" "$PAIRS")
    local wrapped=()
    if [[ -n "$MEM_CAP" ]]; then
        wrapped=(systemd-run --user --scope -p "MemoryMax=$MEM_CAP" -p MemorySwapMax=0 -- /usr/bin/time -v "${cmd[@]}")
    else
        wrapped=(/usr/bin/time -v "${cmd[@]}")
    fi

    echo "=== Running synthetic k=$k (pairs=$PAIRS, load=$(cat /proc/loadavg)) ==="
    set +e
    if (( k >= 8 )) && [[ -e "$HEAVY_LOCK" ]]; then
        (
            L="$(dirname "$HEAVY_LOCK")"
            exec 9>"$L/heavy.lock"
            if ! flock -n 9; then
                exec 9>"$L/heavy-2.lock"
                flock 9
            fi
            KANTE_MEM=1 "${wrapped[@]}"
        ) > "$log" 2>&1
    else
        KANTE_MEM=1 "${wrapped[@]}" > "$log" 2>&1
    fi
    local rc=$?
    set -e
    echo "  k=$k exited $rc (log: $log)"
    grep -E '=== scale|Router::new|after start:|plan EA|plan 4h4c|depart|vehicles|after queries:|lb_graph|Maximum resident|Exit status' "$log" || tail -n 15 "$log"
}

for k in $KS; do
    run_one "$k"
done

"$VENV_PY" - "$WORK_DIR" $KS <<'PY'
import json, os, re, sys
from pathlib import Path

work = Path(sys.argv[1])
ks = [int(x) for x in sys.argv[2:]]

def parse_dur_ms(tok):
    m = re.match(r'^([0-9.]+)(ns|µs|us|ms|s)$', tok)
    if not m:
        return None
    v, u = float(m.group(1)), m.group(2)
    return {'ns': v / 1e6, 'µs': v / 1e3, 'us': v / 1e3, 'ms': v, 's': v * 1000.0}[u]

def parse_mem_line(line):
    m = re.search(r'heap (\d+) MB \(peak (\d+)\), private (\d+) MB, file-backed (\d+) MB, resident (\d+) MB \(peak (\d+)\)', line)
    if not m:
        return {}
    return {
        'heap_mb': int(m.group(1)),
        'heap_peak_mb': int(m.group(2)),
        'private_mb': int(m.group(3)),
        'file_mb': int(m.group(4)),
        'rss_mb': int(m.group(5)),
        'rss_peak_mb': int(m.group(6)),
    }

rows = []
for k in ks:
    p = work / f'k{k}.log'
    txt = p.read_text(encoding='utf-8', errors='replace') if p.exists() else ''
    r = {'k': k, 'exit': None}
    m = re.search(r'Exit status:\s*(\d+)', txt)
    if m:
        r['exit'] = int(m.group(1))
    m = re.search(r'Maximum resident set size \(kbytes\):\s*(\d+)', txt)
    if m:
        r['max_rss_mb'] = round(int(m.group(1)) / 1024.0, 1)
    m = re.search(r'=== scale k=\d+ \((\d+) stops, (\d+) stations, (\d+) patterns, (\d+) trips', txt)
    if m:
        r['stops'], r['stations'], r['patterns'], r['trips'] = map(int, m.groups())
    m = re.search(r'Router::new:\s*([0-9.]+(?:ns|µs|us|ms|s))\s*\(\+([0-9.]+) MB heap\)\s*\|\s*warm_up\+fp:\s*([0-9.]+(?:ns|µs|us|ms|s))\s*\(\+([0-9.]+) MB heap\)', txt)
    if m:
        r['router_new_ms'] = round(parse_dur_ms(m.group(1)), 1)
        r['router_new_heap_mb'] = float(m.group(2))
        r['warm_up_ms'] = round(parse_dur_ms(m.group(3)), 1)
        r['warm_up_heap_mb'] = float(m.group(4))
        r['start_total_ms'] = round(r['router_new_ms'] + r['warm_up_ms'], 1)
    for tag, prefix in [('start', 'after start:'), ('after', 'after queries:')]:
        m = re.search(re.escape(prefix) + r'\s*(.+)', txt)
        if m:
            line = m.group(1)
            r[f'{tag}_mem'] = parse_mem_line(line)
            sm = re.search(r'scratch:\s*(.+)$', line)
            if sm:
                r[f'{tag}_scratch'] = sm.group(1).strip()
    for key, pat in [
        ('plan_ea', r'plan EA\s*\([^)]*\):\s*p50\s+([0-9.]+)\s+ms\s+p95\s+([0-9.]+)\s+ms'),
        ('plan_4h4c', r'plan 4h4c\([^)]*\):\s*p50\s+([0-9.]+)\s+ms\s+p95\s+([0-9.]+)\s+ms'),
        ('depart', r'depart\s*\([^)]*\):\s*p50\s+([0-9.]+)\s+ms\s+p95\s+([0-9.]+)\s+ms'),
        ('vehicles', r'vehicles\s*\([^)]*\):\s*p50\s+([0-9.]+)\s+ms\s+p95\s+([0-9.]+)\s+ms'),
    ]:
        m = re.search(pat, txt)
        if m:
            r[key] = {'p50': float(m.group(1)), 'p95': float(m.group(2))}
    m = re.search(r'lb_graph heap:\s*([0-9.]+)\s+MB', txt)
    if m:
        r['lb_graph_mb'] = float(m.group(1))
    rows.append(r)

(work / 'synthetic-curve.json').write_text(json.dumps(rows, indent=2), encoding='utf-8')

md = []
md.append('| k | Trips | Router::new + warm (ms) | Router+warm heap (MB) | Private after start (MB) | Private after queries (MB) | Max RSS (MB) | lb_graph (MB) | Plan EA p50/p95 (ms) | Plan 4h4c p50/p95 (ms) | Depart p50/p95 (ms) | Vehicles p50/p95 (ms) | Scratch |')
md.append('|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---|')
for r in rows:
    if r.get('exit') != 0:
        md.append(f"| {r['k']} | FAIL (exit {r.get('exit')}) | - | - | - | - | {r.get('max_rss_mb', '-')} | - | - | - | - | - | - |")
        continue
    hp = round((r.get('router_new_heap_mb') or 0) + (r.get('warm_up_heap_mb') or 0), 1)
    priv_start = r.get('start_mem', {}).get('private_mb', '-')
    priv = r.get('after_mem', {}).get('private_mb', '-')
    fmt = lambda k: f"{r[k]['p50']:.2f}/{r[k]['p95']:.2f}" if k in r else '-'
    md.append(
        f"| {r['k']} | {r.get('trips', '-'):,} | {r.get('start_total_ms', '-')} | {hp} | {priv_start} | {priv} | "
        f"{r.get('max_rss_mb', '-')} | {r.get('lb_graph_mb', '-')} | {fmt('plan_ea')} | {fmt('plan_4h4c')} | "
        f"{fmt('depart')} | {fmt('vehicles')} | `{r.get('after_scratch', '-')}` |"
    )
table = '\n'.join(md) + '\n'
(work / 'synthetic-curve.md').write_text(table, encoding='utf-8')
print('\n' + table)
PY
