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


def parses(x):
    try:
        json.loads(x)
        return True
    except ValueError:
        return False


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
        m, kind = member(ls), rnd.choice(("whole", "whole", "cut", "stub"))
        written |= {x.rstrip("\n").encode() for x in ls}
        if kind == "cut":
            m = m[: rnd.randint(10, len(m) - 1)]
        elif kind == "stub":
            m = m[: rnd.randint(1, 9)]
        else:
            whole_ones.append({x.rstrip("\n").encode() for x in ls})
        raw += m
    got = read_lines(raw)
    leaks += any(parses(x) and x not in written for x in got)
    missed += any(not w <= set(got) for w in whole_ones)
check(leaks == 0, f"random damaged files: every line read was written ({leaks} of 400 files)")
check(missed == 0, f"random damaged files: whole members read ({missed} of 400 files missed one)")

# a cut member, then one cut within its header (4 to 9 bytes), then a whole one: the stub is a boundary, so the cut
# member is not decoded on into the stub's bytes
rnd, leaks = random.Random(3), 0
for _ in range(300):
    ls, lc = due_lines("x", 72), due_lines("y", 5)
    m = member(ls)
    got = read_lines(m[: rnd.randint(10, len(m) - 1)] + member(lc)[: rnd.randint(4, 9)] + member(lc))
    written = {x.rstrip("\n").encode() for x in ls + lc}
    leaks += any(parses(x) and x not in written for x in got) or not {x.rstrip("\n").encode() for x in lc} <= set(got)
check(leaks == 0, f"a cut member, a header stub, a whole one: no line mixed in ({leaks} of 300)")
got = read(member(b) + bytes(64))
check(got == want_b, "zeros after the last member are skipped")

print(f"\n{'all ok' if not failed else f'{failed} failed'}")
sys.exit(1 if failed else 0)
