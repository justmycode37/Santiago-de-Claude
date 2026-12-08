"""due_compare.py's reading of a damaged Due archive (due_archive.py stopped mid-write): the whole lines before the
damage and every member after it are read, a whole file reads whole. Exit code 1 on any failure.

    python3 -I livemap/measure/test_due_compare.py
"""
import gzip
import json
import os
import random
import sys
import tempfile
import zlib
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import due_compare as DC  # noqa: E402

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
    """A member as gzip.open("at") wrote it: a header with the file's name (FLG 8)."""
    with tempfile.TemporaryDirectory() as d:
        p = os.path.join(d, "due-2026-12-08.jsonl.gz")
        with gzip.open(p, "at", encoding="utf-8") as f:
            f.write("".join(ls))
        with open(p, "rb") as f:
            return f.read()


def stream_member(ls):
    """A member as gzip.open("at") left it when killed mid-write: the deflate stream flushed but not finished."""
    c = zlib.compressobj(6, zlib.DEFLATED, 31)
    return c.compress("".join(ls).encode()) + c.flush(zlib.Z_SYNC_FLUSH)


def read_lines(raw):
    with tempfile.TemporaryDirectory() as d:
        p = os.path.join(d, "due-2026-12-08.jsonl.gz")
        with open(p, "wb") as f:
            f.write(raw)
        return list(DC.gzip_lines(p))


def read(raw):
    out = []
    for x in read_lines(raw):
        try:
            r = json.loads(x)
        except ValueError:  # as load_archive: a garbled line is skipped
            out.append(None)
            continue
        out.append(r.get("station", "WRONG") if isinstance(r, dict) else "WRONG")  # parses, yet was never written
    return out


a, b, c = lines("a", 3000), lines("b", 200), lines("c", 5)
whole = member(a) + member(b) + member(c)
check(read(whole) == [json.loads(x)["station"] for x in a + b + c], "whole members: every line, in order")

# a member cut short (the archiver stopped), then the next run's member
cut = stream_member(a)
got = read(cut + member(b))
want_b = [json.loads(x)["station"] for x in b]
check(got[-len(want_b):] == want_b, "after a cut member: the next member whole")
head = got[: -len(want_b)]
check(0 < len(head) <= len(a) and head == [f"a{i}" for i in range(len(head))], f"the cut member's whole lines ({len(head)} of {len(a)})")

# cut in the middle of the compressed bytes (not at a flush point)
half = member(a)[: len(member(a)) // 2]
got = read(half + member(b) + member(c))
check(got[-len(b) - len(c):] == want_b + [f"c{i}" for i in range(5)], "after a member cut mid-block: both members whole")
check(len(got) - len(b) - len(c) > 1000 and got[: -len(b) - len(c)] == [f"a{i}" for i in range(len(got) - len(b) - len(c))],
      "the lines before the cut, none garbled")

# today's file read while being written: the last member cut short
got = read(member(b) + member(a)[:5000])
check(got[: len(b)] == want_b and got[len(b):] == [f"a{i}" for i in range(len(got) - len(b))], "a last member cut short: what came before")

# junk where a member should start, and a corrupt member
got = read(member(b) + b"\x00junk" + member(c))
check(got == want_b + [f"c{i}" for i in range(5)], "junk between members is skipped")
want_c, ok_tail, ok_head = [f"c{i}" for i in range(5)], True, True
for k in range(20, 97, 7):  # a flipped byte at several places: its member's text is not trusted
    bad = bytearray(member(a))
    bad[len(bad) * k // 100] ^= 0xFF
    got = read(bytes(bad) + member(c))
    ok_tail &= got[-5:] == want_c
    ok_head &= got[:-5] == []
check(ok_tail, "after a corrupt member: the next member whole")
check(ok_head, "a corrupt member gives no lines (they may decode wrong)")
# the magic's bytes (1f 8b 08) by chance inside a cut member: in its header's mtime, and in its data (stored blocks
# keep it as is); the lines after it are still read
fake = gzip.compress("".join(a[:1500]).encode() + b"\x1f\x8b\x08 not json\n" + "".join(a[1500:]).encode(),
                     compresslevel=0, mtime=0x088B1F00)[:-100]
got = read(fake + member(b))
check(got[-len(b):] == want_b and len(got) > 2900 and [s for s in got[:-len(b)] if s] == [f"a{i}" for i in range(len(got) - len(b) - 1)],
      "a cut member with the magic's bytes inside: its lines past them, then the next member")
got = read(fake)
check(len(got) > 2900 and [s for s in got if s] == [f"a{i}" for i in range(len(got) - 1)], "the same, as the last member")

# damaged members in a row (an archiver restarting and stopped again): each keeps what it has
got = read(half + member(b)[: len(member(b)) // 2] + member(c))
n_a = sum(1 for s in got if s and s[0] == "a")
n_b = sum(1 for s in got if s and s[0] == "b")
check(n_a > 1000 and 0 < n_b < len(b) and got[-5:] == want_c and None not in got, f"two cut members in a row ({n_a} + {n_b} lines), then a whole one")
bad = bytearray(member(b))
bad[len(bad) // 2] ^= 0xFF
got = read(half + bytes(bad) + member(c))
check(sum(1 for s in got if s and s[0] == "a") > 1000 and got[-5:] == want_c and not any(s and s[0] == "b" for s in got),
      "a cut member, then a corrupt one: the first's lines, none of the second's")
rs = [member(lines(f"r{k}-", 300)) for k in range(50)]
got = read(b"".join(m[: len(m) // 2] for m in rs))
check(50 * 50 < len(got) < 50 * 300 and None not in got and all(s.startswith("r") for s in got), f"50 cut members in a row: each its lines ({len(got)})")

# files of whole and cut members at random, cut members as long as a header or shorter too (an archiver stopped right
# after opening the file): every line read was written as it is (a member decoded on into another's bytes makes
# lines that parse yet were never written), every whole member read whole. Lines like Due's, so that such mixing
# finds text to copy. (A corrupt member zlib cannot catch may give its own wrong text, a known limit, see inflate.)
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
        elif kind == "stub":  # cut within the header (an old member's: within its file name too)
            m = m[: rnd.randint(1, 9 if m[3] == 0 else 33)]
        else:
            whole_ones.append({x.rstrip("\n").encode() for x in ls})
        raw += m
    got = read_lines(raw)
    leaks += any(x not in written for x in got)
    missed += any(not w <= set(got) for w in whole_ones)
check(leaks == 0, f"random damaged files: every line read was written ({leaks} of 400 files)")
check(missed == 0, f"random damaged files: whole members read ({missed} of 400 files missed one)")

# a cut member, then one or two members cut within their header (every length pair), then a whole one or the end:
# the stubs are boundaries, so the cut member is not decoded on into their bytes
# (repetitive lines, so that a member decoded on into foreign bytes finds text to copy and makes whole lines)
leaks, n = 0, 0
ls, lc = lines("x", 40), lines("y", 5)
m, mc = member(ls), member(lc)
written = {x.rstrip("\n").encode() for x in ls + lc}
for cut in range(20, len(m) - 1, 5):
    for s1 in range(1, 10):
        for s2 in (0, 1, 2, 8):
            for tail in (mc, b""):
                got = read_lines(m[:cut] + mc[:s1] + mc[:s2] + tail)
                n += 1
                leaks += any(x not in written for x in got) or (tail != b"" and not {x.rstrip("\n").encode() for x in lc} <= set(got))
check(leaks == 0, f"a cut member, header stubs, then a whole one or the end: no line mixed in ({leaks} of {n})")

# load_archive on a damaged day: the predictions of the whole members, none from the damage; text beyond ASCII
due = [{"tripId": f"t{i}", "serviceDate": "2026-12-08", "seq": 3, "quayId": "ch:1:sloid:7000:1:2", "aimedArr": 1796720000 + 60 * i,
        "arr": 1796720030 + 60 * i, "live": "observed", "line": "Genève 1", "mode": "tram"} for i in range(10)]
rec = json.dumps({"t": 1796719000, "recv": 1796719000.5, "station": "8507000", "uic": 8507000, "complete": True, "due": due},
                 ensure_ascii=False) + "\n"
with tempfile.TemporaryDirectory() as d:
    with open(os.path.join(d, "due-2026-12-08.jsonl.gz"), "wb") as f:
        f.write(old_member([rec])[:-30] + member([rec]) + member([rec])[:5] + member(["[1, 2]\n", rec]))
    preds = DC.load_archive(d, None)
check(sum(len(v) for v in preds.values()) == 20 and all(k[2] == "geneve1" for k in preds),
      f"load_archive: the whole members' predictions, a line not an object skipped ({sum(len(v) for v in preds.values())} of 20)")
got = read(member(b) + bytes(64))
check(got == want_b, "zeros after the last member are skipped")

print(f"\n{'all ok' if not failed else f'{failed} failed'}")
sys.exit(1 if failed else 0)
