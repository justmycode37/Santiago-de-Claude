"""Tests for ist_daten_hops.py's reading of damaged Due archives. Run: python3 -I engine/tools/measure/test_due_compare.py"""

import atexit, gzip, itertools, json, random, sys, tempfile, zlib
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import ist_daten_hops as DC  # noqa: E402

TMP = tempfile.TemporaryDirectory()
atexit.register(TMP.cleanup)
ARCHIVE, failed = Path(TMP.name) / "due-2026-12-08.jsonl.gz", 0


def check(ok, what):
    global failed
    failed += not ok
    print(("  ok    " if ok else "  FAIL  ") + what)


def old_member(ls):
    with gzip.open(ARCHIVE, "wt", encoding="utf-8") as f:
        f.write("".join(ls))
    return ARCHIVE.read_bytes()


read_lines = lambda raw: (ARCHIVE.write_bytes(raw), list(DC.gzip_lines(str(ARCHIVE))))[1]


def parse(x):
    try:
        r = json.loads(x)
        return r.get("station", "WRONG") if isinstance(r, dict) else "WRONG"
    except ValueError:
        return None


lines = lambda tag, n: [json.dumps({"station": f"{tag}{i}", "pad": "x" * (i % 50)}) + "\n" for i in range(n)]
tags, member = (lambda tag, n: [f"{tag}{i}" for i in range(n)]), (lambda ls: gzip.compress("".join(ls).encode()))
stream_member = lambda ls: (
    (c := zlib.compressobj(6, zlib.DEFLATED, 31)).compress("".join(ls).encode()) + c.flush(zlib.Z_SYNC_FLUSH)
)
flip = lambda raw, pos: raw[:pos] + bytes([raw[pos] ^ 0xFF]) + raw[pos + 1 :]
read = lambda raw: [parse(x) for x in read_lines(raw)]
enc, cnt = (lambda ls: {x.rstrip("\n").encode() for x in ls}), (lambda xs, p: sum(bool(s) and s[0] == p for s in xs))
a, b, c = lines("a", 3000), lines("b", 200), lines("c", 5)
ma, mb, mc = member(a), member(b), member(c)
half, wb, wc = ma[: len(ma) // 2], tags("b", len(b)), tags("c", len(c))
g_cut, g_mid, g_last = read(stream_member(a) + mb), read(half + mb + mc), read(mb + ma[:5000])
head, tail_n = g_cut[: -len(wb)], len(b) + len(c)
cor = [read(flip(ma, len(ma) * k // 100) + mc) for k in range(20, 97, 7)]
fake = gzip.compress(
    "".join(a[:1500]).encode() + b"\x1f\x8b\x08 not json\n" + "".join(a[1500:]).encode(),
    compresslevel=0,
    mtime=0x088B1F00,
)[:-100]
g_fk1, g_fk2 = read(fake + mb), read(fake)
g_2cut, g_cc = read(half + mb[: len(mb) // 2] + mc), read(half + flip(mb, len(mb) // 2) + mc)
n_a, n_b = cnt(g_2cut, "a"), cnt(g_2cut, "b")
g_50 = read(b"".join(m[: len(m) // 2] for m in (member(lines(f"r{k}-", 300)) for k in range(50))))
for ok, what in (
    (read(ma + mb + mc) == tags("a", len(a)) + wb + wc, "whole members: every line, in order"),
    (g_cut[-len(wb) :] == wb, "after a cut member: the next member whole"),
    (
        0 < len(head) <= len(a) and head == tags("a", len(head)),
        f"the cut member's whole lines ({len(head)} of {len(a)})",
    ),
    (g_mid[-tail_n:] == wb + wc, "after a member cut mid-block: both members whole"),
    (
        len(g_mid) - tail_n > 1000 and g_mid[:-tail_n] == tags("a", len(g_mid) - tail_n),
        "the lines before the cut, none garbled",
    ),
    (
        g_last[: len(b)] == wb and g_last[len(b) :] == tags("a", len(g_last) - len(b)),
        "a last member cut short: what came before",
    ),
    (read(mb + b"\x00junk" + mc) == wb + wc, "junk between members is skipped"),
    (all(g[-5:] == wc for g in cor), "after a corrupt member: the next member whole"),
    (all(g[:-5] == [] for g in cor), "a corrupt member gives no lines (they may decode wrong)"),
    (
        g_fk1[-len(b) :] == wb
        and len(g_fk1) > 2900
        and [s for s in g_fk1[: -len(b)] if s] == tags("a", len(g_fk1) - len(b) - 1),
        "a cut member with the magic's bytes inside: its lines past them, then the next member",
    ),
    (len(g_fk2) > 2900 and [s for s in g_fk2 if s] == tags("a", len(g_fk2) - 1), "the same, as the last member"),
    (
        n_a > 1000 and 0 < n_b < len(b) and g_2cut[-5:] == wc and None not in g_2cut,
        f"two cut members in a row ({n_a} + {n_b} lines), then a whole one",
    ),
    (
        cnt(g_cc, "a") > 1000 and g_cc[-5:] == wc and cnt(g_cc, "b") == 0,
        "a cut member, then a corrupt one: the first's lines, none of the second's",
    ),
    (
        50 * 50 < len(g_50) < 50 * 300 and None not in g_50 and all(s.startswith("r") for s in g_50),
        f"50 cut members in a row: each its lines ({len(g_50)})",
    ),
    (read(mb + bytes(64)) == wb, "zeros after the last member are skipped"),
):
    check(ok, what)
rnd, leaks, missed = random.Random(7), 0, 0
due_lines = lambda tag, n: [
    json.dumps(
        {
            "t": rnd.randint(1, 10**9),
            "station": f"{tag}{i}",
            "due": [
                {
                    "tripId": f"ch:1:sjyid:{rnd.randint(1, 99999)}",
                    "line": str(rnd.randint(1, 30)),
                    "arr": rnd.randint(1, 10**9),
                    "live": rnd.choice(("observed", "predicted")),
                }
                for _ in range(rnd.randint(0, 4))
            ],
        }
    )
    + "\n"
    for i in range(n)
]
for f in range(400):
    raw, written, whole_ones = b"", set(), []
    for k in range(rnd.randint(1, 6)):
        ls = due_lines(f"f{f}m{k}-", rnd.choice((3, 40, 72)))
        m, kind = rnd.choice((member, old_member))(ls), rnd.choice(("whole", "whole", "cut", "stub", "stub"))
        written |= enc(ls)
        if kind == "whole":
            whole_ones.append(enc(ls))
        else:
            m = m[: rnd.randint(10, len(m) - 1) if kind == "cut" else rnd.randint(1, 9 if m[3] == 0 else 33)]
        raw += m
    got = read_lines(raw)
    leaks, missed = leaks + any(x not in written for x in got), missed + any(not w <= set(got) for w in whole_ones)
check(leaks == 0, f"random damaged files: every line read was written ({leaks} of 400 files)")
check(missed == 0, f"random damaged files: whole members read ({missed} of 400 files missed one)")
ls, lc = lines("x", 40), lines("y", 5)
m, m2, written, want_lc = member(ls), member(lc), enc(ls + lc), enc(lc)
cases = list(itertools.product(range(20, len(m) - 1, 5), range(1, 10), (0, 1, 2, 8), (m2, b"")))
leaks = sum(
    any(x not in written for x in g) or (tail != b"" and not want_lc <= set(g))
    for cut, s1, s2, tail in cases
    for g in (read_lines(m[:cut] + m2[:s1] + m2[:s2] + tail),)
)
check(
    leaks == 0, f"a cut member, header stubs, then a whole one or the end: no line mixed in ({leaks} of {len(cases)})"
)
due = [
    {
        "tripId": f"t{i}",
        "serviceDate": "2026-12-08",
        "seq": 3,
        "quayId": "ch:1:sloid:7000:1:2",
        "aimedArr": 1796720000 + 60 * i,
        "arr": 1796720030 + 60 * i,
        "live": "observed",
        "line": "Genève 1",
        "mode": "tram",
    }
    for i in range(10)
]
rec = (
    json.dumps(
        {"t": 1796719000, "recv": 1796719000.5, "station": "8507000", "uic": 8507000, "complete": True, "due": due},
        ensure_ascii=False,
    )
    + "\n"
)
ARCHIVE.write_bytes(old_member([rec])[:-30] + member([rec]) + member([rec])[:5] + member(["[1, 2]\n", rec]))
preds = DC.load_archive(TMP.name, None)
check(
    sum(len(v) for v in preds.values()) == 20 and all(k[2] == "geneve1" for k in preds),
    f"load_archive: the whole members' predictions, a line not an object skipped ({sum(len(v) for v in preds.values())} of 20)",
)
print(f"\n{'all ok' if not failed else f'{failed} failed'}")
sys.exit(1 if failed else 0)
