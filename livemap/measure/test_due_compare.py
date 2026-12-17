"""Tests for ist_daten_hops.py's reading of damaged Due archives. Run: python3 -I livemap/measure/test_due_compare.py"""
import gzip, json, os, random, sys, tempfile, zlib
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import ist_daten_hops as DC  # noqa: E402

failed = 0

def check(ok, what):
    global failed
    failed += not ok
    print(("  ok    " if ok else "  FAIL  ") + what)

def lines(tag, n):
    return [json.dumps({"station": f"{tag}{i}", "pad": "x" * (i % 50)}) + "\n" for i in range(n)]

def member(ls):
    return gzip.compress("".join(ls).encode())

def old_member(ls):
    with tempfile.TemporaryDirectory() as d:
        p = os.path.join(d, "due-2026-12-08.jsonl.gz")
        with gzip.open(p, "at", encoding="utf-8") as f:
            f.write("".join(ls))
        return Path(p).read_bytes()

def stream_member(ls):
    c = zlib.compressobj(6, zlib.DEFLATED, 31)
    return c.compress("".join(ls).encode()) + c.flush(zlib.Z_SYNC_FLUSH)

def read_lines(raw):
    with tempfile.TemporaryDirectory() as d:
        p = os.path.join(d, "due-2026-12-08.jsonl.gz")
        Path(p).write_bytes(raw)
        return list(DC.gzip_lines(p))

def read(raw):
    out = []
    for x in read_lines(raw):
        try:
            r = json.loads(x)
        except ValueError:
            out.append(None)
            continue
        out.append(r.get("station", "WRONG") if isinstance(r, dict) else "WRONG")
    return out

a, b, c = lines("a", 3000), lines("b", 200), lines("c", 5)
want_b, want_c = [f"b{i}" for i in range(len(b))], [f"c{i}" for i in range(len(c))]
check(read(member(a) + member(b) + member(c)) == [f"a{i}" for i in range(len(a))] + want_b + want_c, "whole members: every line, in order")

got = read(stream_member(a) + member(b))
head = got[: -len(want_b)]
check(got[-len(want_b):] == want_b, "after a cut member: the next member whole")
check(0 < len(head) <= len(a) and head == [f"a{i}" for i in range(len(head))], f"the cut member's whole lines ({len(head)} of {len(a)})")

half = member(a)[: len(member(a)) // 2]
got = read(half + member(b) + member(c))
check(got[-len(b) - len(c):] == want_b + want_c, "after a member cut mid-block: both members whole")
check(len(got) - len(b) - len(c) > 1000 and got[: -len(b) - len(c)] == [f"a{i}" for i in range(len(got) - len(b) - len(c))],
      "the lines before the cut, none garbled")

got = read(member(b) + member(a)[:5000])
check(got[: len(b)] == want_b and got[len(b):] == [f"a{i}" for i in range(len(got) - len(b))], "a last member cut short: what came before")
check(read(member(b) + b"\x00junk" + member(c)) == want_b + want_c, "junk between members is skipped")

ok_tail, ok_head = True, True
for k in range(20, 97, 7):
    bad = bytearray(member(a))
    bad[len(bad) * k // 100] ^= 0xFF
    got = read(bytes(bad) + member(c))
    ok_tail &= got[-5:] == want_c
    ok_head &= got[:-5] == []
check(ok_tail, "after a corrupt member: the next member whole")
check(ok_head, "a corrupt member gives no lines (they may decode wrong)")

fake = gzip.compress("".join(a[:1500]).encode() + b"\x1f\x8b\x08 not json\n" + "".join(a[1500:]).encode(),
                     compresslevel=0, mtime=0x088B1F00)[:-100]
got = read(fake + member(b))
check(got[-len(b):] == want_b and len(got) > 2900 and [s for s in got[:-len(b)] if s] == [f"a{i}" for i in range(len(got) - len(b) - 1)],
      "a cut member with the magic's bytes inside: its lines past them, then the next member")
got = read(fake)
check(len(got) > 2900 and [s for s in got if s] == [f"a{i}" for i in range(len(got) - 1)], "the same, as the last member")

got = read(half + member(b)[: len(member(b)) // 2] + member(c))
n_a, n_b = sum(1 for s in got if s and s[0] == "a"), sum(1 for s in got if s and s[0] == "b")
check(n_a > 1000 and 0 < n_b < len(b) and got[-5:] == want_c and None not in got, f"two cut members in a row ({n_a} + {n_b} lines), then a whole one")
bad = bytearray(member(b))
bad[len(bad) // 2] ^= 0xFF
got = read(half + bytes(bad) + member(c))
check(sum(1 for s in got if s and s[0] == "a") > 1000 and got[-5:] == want_c and not any(s and s[0] == "b" for s in got),
      "a cut member, then a corrupt one: the first's lines, none of the second's")

rs = [member(lines(f"r{k}-", 300)) for k in range(50)]
got = read(b"".join(m[: len(m) // 2] for m in rs))
check(50 * 50 < len(got) < 50 * 300 and None not in got and all(s.startswith("r") for s in got), f"50 cut members in a row: each its lines ({len(got)})")

def due_lines(tag, n):
    return [json.dumps({"t": rnd.randint(1, 10**9), "station": f"{tag}{i}", "due": [
        {"tripId": f"ch:1:sjyid:{rnd.randint(1, 99999)}", "line": str(rnd.randint(1, 30)), "arr": rnd.randint(1, 10**9),
         "live": rnd.choice(("observed", "predicted"))} for _ in range(rnd.randint(0, 4))]}) + "\n" for i in range(n)]

rnd, leaks, missed = random.Random(7), 0, 0
for f in range(400):
    raw, written, whole_ones = b"", set(), []
    for k in range(rnd.randint(1, 6)):
        ls = due_lines(f"f{f}m{k}-", rnd.choice((3, 40, 72)))
        m, kind = rnd.choice((member, old_member))(ls), rnd.choice(("whole", "whole", "cut", "stub", "stub"))
        written |= {x.rstrip("\n").encode() for x in ls}
        if kind == "cut":
            m = m[: rnd.randint(10, len(m) - 1)]
        elif kind == "stub":
            m = m[: rnd.randint(1, 9 if m[3] == 0 else 33)]
        else:
            whole_ones.append({x.rstrip("\n").encode() for x in ls})
        raw += m
    got = read_lines(raw)
    leaks += any(x not in written for x in got)
    missed += any(not w <= set(got) for w in whole_ones)
check(leaks == 0, f"random damaged files: every line read was written ({leaks} of 400 files)")
check(missed == 0, f"random damaged files: whole members read ({missed} of 400 files missed one)")

leaks, n = 0, 0
ls, lc = lines("x", 40), lines("y", 5)
m, mc = member(ls), member(lc)
written, want_lc = {x.rstrip("\n").encode() for x in ls + lc}, {x.rstrip("\n").encode() for x in lc}
for cut in range(20, len(m) - 1, 5):
    for s1 in range(1, 10):
        for s2 in (0, 1, 2, 8):
            for tail in (mc, b""):
                got = read_lines(m[:cut] + mc[:s1] + mc[:s2] + tail)
                n += 1
                leaks += any(x not in written for x in got) or (tail != b"" and not want_lc <= set(got))
check(leaks == 0, f"a cut member, header stubs, then a whole one or the end: no line mixed in ({leaks} of {n})")

due = [{"tripId": f"t{i}", "serviceDate": "2026-12-08", "seq": 3, "quayId": "ch:1:sloid:7000:1:2", "aimedArr": 1796720000 + 60 * i,
        "arr": 1796720030 + 60 * i, "live": "observed", "line": "Genève 1", "mode": "tram"} for i in range(10)]
rec = json.dumps({"t": 1796719000, "recv": 1796719000.5, "station": "8507000", "uic": 8507000, "complete": True, "due": due}, ensure_ascii=False) + "\n"
with tempfile.TemporaryDirectory() as d:
    Path(d, "due-2026-12-08.jsonl.gz").write_bytes(old_member([rec])[:-30] + member([rec]) + member([rec])[:5] + member(["[1, 2]\n", rec]))
    preds = DC.load_archive(d, None)
check(sum(len(v) for v in preds.values()) == 20 and all(k[2] == "geneve1" for k in preds),
      f"load_archive: the whole members' predictions, a line not an object skipped ({sum(len(v) for v in preds.values())} of 20)")
check(read(member(b) + bytes(64)) == want_b, "zeros after the last member are skipped")

print(f"\n{'all ok' if not failed else f'{failed} failed'}")
sys.exit(1 if failed else 0)
