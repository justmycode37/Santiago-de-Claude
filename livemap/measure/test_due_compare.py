"""due_compare.py's reading of a damaged Due archive (due_archive.py stopped mid-write): the whole lines before the
damage and every member after it are read, a whole file reads whole. Exit code 1 on any failure.

    python3 -I livemap/measure/test_due_compare.py
"""
import gzip
import json
import os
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


def read(raw):
    with tempfile.TemporaryDirectory() as d:
        p = os.path.join(d, "due-2026-12-08.jsonl.gz")
        with open(p, "wb") as f:
            f.write(raw)
        out = []
        for x in DC.gzip_lines(p):
            try:
                out.append(json.loads(x)["station"])
            except ValueError:  # as load_archive: a garbled line is skipped
                out.append(None)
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
check(got[: -len(b) - len(c)] == [f"a{i}" for i in range(len(got) - len(b) - len(c))], "the lines before the cut, none garbled")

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
got = read(member(b) + bytes(64))
check(got == want_b, "zeros after the last member are skipped")

print(f"\n{'all ok' if not failed else f'{failed} failed'}")
sys.exit(1 if failed else 0)
