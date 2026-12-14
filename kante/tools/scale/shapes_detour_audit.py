#!/usr/bin/env python3
"""Audit drawn-length / straight-length detour ratios over ALL hops of shapes.bin.

Reads both `shapes-v1` (main reference) and `shapes-v3` (candidate / DACH) directly
via mmap without requiring any requests or a running server.

Reports:
  - Distribution of drawn_m / straight_m across all non-straight hops (both distinct
    hops and pattern hops; counts above 3x, 5x, 10x for straight_m >= --min-straight-m),
  - Top N (default 30) worst detour hops for reference and for candidate,
  - Every hop (aligned by (pattern_idx, hop_idx)) whose ratio rose above --rise-ratio
    (default 5.0) in candidate vs reference, with start/end coordinates and lengths.
"""
import argparse
import array
import json
import math
import mmap
import struct
import sys
from pathlib import Path

MAGIC = b'KANTE\x00\x00\x02'
END = b'KANTEEND'
TRAILER = 32
NONE = 0xFFFFFFFF
KIND_NAMES = {0: 'net', 1: 'rel', 2: 'straight'}


def dist_m_e7(lat1, lon1, lat2, lon2):
    la1, lo1 = lat1 * 1e-7, lon1 * 1e-7
    la2, lo2 = lat2 * 1e-7, lon2 * 1e-7
    lat0 = 0.5 * (la1 + la2)
    dy = (la2 - la1) * 111319.49079327358
    dx = (lo2 - lo1) * 111319.49079327358 * math.cos(math.radians(lat0))
    return math.hypot(dx, dy)


class ShapesFile:
    def __init__(self, path):
        self.path = str(path)
        self._f = open(path, 'rb')
        self.mm = mmap.mmap(self._f.fileno(), 0, access=mmap.ACCESS_READ)
        b = self.mm
        if len(b) < 12 + TRAILER or b[:8] != MAGIC:
            raise ValueError(f'{path}: not a KANTE v2 cache file')
        slen = struct.unpack_from('<I', b, 8)[0]
        self.schema = b[12:12 + slen].decode('utf-8')
        off, hlen, total = struct.unpack_from('<QQQ', b, len(b) - TRAILER)
        if b[len(b) - 8:] != END or total != len(b):
            raise ValueError(f'{path}: damaged trailer')
        hdr = b[off:off + hlen]
        pos = 0

        def u64():
            nonlocal pos
            v = struct.unpack_from('<Q', hdr, pos)[0]
            pos += 8
            return v

        def arr():
            return u64(), u64()

        self.timetable = u64()
        if self.schema == 'shapes-v1':
            self.net_fp = 0
            a_pat = arr()
            a_soff = arr()
            a_shops = arr()
            a_rel = arr()
            a_hoff = arr()
            a_pts = arr()
            a_hkind = arr()
            a_hm = (0, 0)
        elif self.schema in ('shapes-v2', 'shapes-v3'):
            self.net_fp = u64()
            a_pat = arr()
            _a_skeys = arr()
            a_soff = arr()
            a_shops = arr()
            a_rel = arr()
            a_hoff = arr()
            a_pts = arr()
            a_hkind = arr()
            a_hm = arr()
        else:
            raise ValueError(f'{path}: unsupported shapes schema {self.schema!r}')

        self.pattern_shape = self._u32_arr(a_pat)
        self.shape_off = self._u32_arr(a_soff)
        self.shape_hops = self._u32_arr(a_shops)
        self.hop_off = self._u32_arr(a_hoff)
        self.pts_i32 = self._i32_arr((a_pts[0], a_pts[1] * 2))
        self.hop_kind = memoryview(b)[a_hkind[0]:a_hkind[0] + a_hkind[1]]
        self.hop_m = self._f32_arr(a_hm) if a_hm[1] > 0 else None

    def _u32_arr(self, desc):
        off, n = desc
        a = array.array('I')
        if n:
            a.frombytes(self.mm[off:off + n * 4])
        return a

    def _i32_arr(self, desc):
        off, n = desc
        a = array.array('i')
        if n:
            a.frombytes(self.mm[off:off + n * 4])
        return a

    def _f32_arr(self, desc):
        off, n = desc
        a = array.array('f')
        if n:
            a.frombytes(self.mm[off:off + n * 4])
        return a

    def close(self):
        self.hop_kind.release()
        self.mm.close()
        self._f.close()

    def hop_metrics(self, h):
        """Return (kind, straight_m, drawn_m, start_latlon, end_latlon) for distinct hop h."""
        kind = self.hop_kind[h]
        i0 = self.hop_off[h]
        i1 = self.hop_off[h + 1]
        if i1 <= i0 + 1:
            return kind, 0.0, 0.0, (0.0, 0.0), (0.0, 0.0)
        pts = self.pts_i32
        la0, lo0 = pts[i0 * 2], pts[i0 * 2 + 1]
        la1, lo1 = pts[(i1 - 1) * 2], pts[(i1 - 1) * 2 + 1]
        straight = dist_m_e7(la0, lo0, la1, lo1)
        if self.hop_m is not None:
            drawn = float(self.hop_m[h])
        else:
            drawn = 0.0
            pla, plo = la0, lo0
            lat_rad = math.radians(la0 * 1e-7)
            ky = 111319.49079327358 * 1e-7
            kx = ky * math.cos(lat_rad)
            for idx in range(i0 + 1, i1):
                cla, clo = pts[idx * 2], pts[idx * 2 + 1]
                drawn += math.hypot((clo - plo) * kx, (cla - pla) * ky)
                pla, plo = cla, clo
        return kind, straight, drawn, (round(la0 * 1e-7, 6), round(lo0 * 1e-7, 6)), (round(la1 * 1e-7, 6), round(lo1 * 1e-7, 6))


def audit_single(sf, min_straight_m=50.0, top_n=30):
    nh = len(sf.hop_kind)
    # Precompute metrics for all distinct hops once
    hop_info = [None] * nh
    distinct_ratios = []
    counts_distinct = {'total': nh, 'non_straight': 0, 'eligible': 0, 'gt_3x': 0, 'gt_5x': 0, 'gt_10x': 0}

    # Map distinct hop -> first (pattern_idx, hop_pos) that uses it, and count pattern hops
    hop_example_pat = {}
    counts_pat = {'total': 0, 'non_straight': 0, 'eligible': 0, 'gt_3x': 0, 'gt_5x': 0, 'gt_10x': 0}

    for h in range(nh):
        kind, straight, drawn, p0, p1 = sf.hop_metrics(h)
        ratio = (drawn / straight) if straight >= 1.0 else 0.0
        hop_info[h] = (kind, straight, drawn, ratio, p0, p1)
        if kind != 2:
            counts_distinct['non_straight'] += 1
            if straight >= min_straight_m:
                counts_distinct['eligible'] += 1
                if ratio > 3.0:
                    counts_distinct['gt_3x'] += 1
                if ratio > 5.0:
                    counts_distinct['gt_5x'] += 1
                if ratio > 10.0:
                    counts_distinct['gt_10x'] += 1
                if ratio > 3.0:
                    distinct_ratios.append((ratio, h))

    for pat_idx, s in enumerate(sf.pattern_shape):
        if s == NONE:
            continue
        s0, s1 = sf.shape_off[s], sf.shape_off[s + 1]
        for pos in range(s1 - s0):
            h = sf.shape_hops[s0 + pos]
            if h not in hop_example_pat:
                hop_example_pat[h] = (pat_idx, pos)
            kind, straight, drawn, ratio, _p0, _p1 = hop_info[h]
            counts_pat['total'] += 1
            if kind != 2:
                counts_pat['non_straight'] += 1
                if straight >= min_straight_m:
                    counts_pat['eligible'] += 1
                    if ratio > 3.0:
                        counts_pat['gt_3x'] += 1
                    if ratio > 5.0:
                        counts_pat['gt_5x'] += 1
                    if ratio > 10.0:
                        counts_pat['gt_10x'] += 1

    distinct_ratios.sort(reverse=True)
    worst = []
    for ratio, h in distinct_ratios[:top_n]:
        kind, straight, drawn, ratio, p0, p1 = hop_info[h]
        pat_ex = hop_example_pat.get(h, (-1, -1))
        worst.append({
            'hop_id': h,
            'pattern_idx': pat_ex[0],
            'hop_pos': pat_ex[1],
            'kind': KIND_NAMES.get(kind, str(kind)),
            'straight_m': round(straight, 1),
            'drawn_m': round(drawn, 1),
            'ratio': round(ratio, 2),
            'start': list(p0),
            'end': list(p1),
        })

    return {
        'path': sf.path,
        'schema': sf.schema,
        'patterns': len(sf.pattern_shape),
        'min_straight_m': min_straight_m,
        'distinct_hops': counts_distinct,
        'pattern_hops': counts_pat,
        'worst': worst,
    }, hop_info


def compare_risen(ref_sf, ref_info, cand_sf, cand_info, min_straight_m=50.0, rise_ratio=5.0):
    """Find every unique hop (keyed by cand hop_id) whose ratio rose above `rise_ratio` vs ref."""
    npat = min(len(ref_sf.pattern_shape), len(cand_sf.pattern_shape))
    risen_by_cand_hop = {}
    for pat in range(npat):
        rs = ref_sf.pattern_shape[pat]
        cs = cand_sf.pattern_shape[pat]
        if rs == NONE or cs == NONE:
            continue
        r0, r1 = ref_sf.shape_off[rs], ref_sf.shape_off[rs + 1]
        c0, c1 = cand_sf.shape_off[cs], cand_sf.shape_off[cs + 1]
        if (r1 - r0) != (c1 - c0):
            continue
        for pos in range(r1 - r0):
            ch = cand_sf.shape_hops[c0 + pos]
            if ch in risen_by_cand_hop:
                risen_by_cand_hop[ch]['pattern_count'] += 1
                continue
            ck, cs_m, cd_m, cr, cp0, cp1 = cand_info[ch]
            if ck == 2 or cs_m < min_straight_m or cr <= rise_ratio:
                continue
            rh = ref_sf.shape_hops[r0 + pos]
            rk, rs_m, rd_m, rr, _rp0, _rp1 = ref_info[rh]
            # Risen above rise_ratio: either ref was <= rise_ratio (or straight), or ratio jumped > +10%
            if rk == 2 or rr <= rise_ratio or cr > rr * 1.10:
                risen_by_cand_hop[ch] = {
                    'cand_hop_id': ch,
                    'ref_hop_id': rh,
                    'pattern_idx': pat,
                    'hop_pos': pos,
                    'pattern_count': 1,
                    'ref_kind': KIND_NAMES.get(rk, str(rk)),
                    'cand_kind': KIND_NAMES.get(ck, str(ck)),
                    'straight_m': round(cs_m, 1),
                    'ref_drawn_m': round(rd_m, 1),
                    'cand_drawn_m': round(cd_m, 1),
                    'delta_m': round(cd_m - rd_m, 1),
                    'ref_ratio': round(rr, 2),
                    'cand_ratio': round(cr, 2),
                    'start': list(cp0),
                    'end': list(cp1),
                }
    return sorted(risen_by_cand_hop.values(), key=lambda x: (-x['cand_ratio'], -x['delta_m']))


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument('--ref', help='Path to reference shapes.bin (e.g. main)')
    ap.add_argument('--cand', required=True, help='Path to candidate shapes.bin')
    ap.add_argument('--min-straight-m', type=float, default=50.0,
                    help='Minimum straight-line hop distance in metres for ratio stats (default: 50)')
    ap.add_argument('--rise-ratio', type=float, default=5.0,
                    help='Flag hops whose ratio rose above this threshold vs ref (default: 5.0)')
    ap.add_argument('--top', type=int, default=30, help='Number of worst hops to list per engine (default: 30)')
    ap.add_argument('--out', help='Optional JSON output path')
    args = ap.parse_args()

    cand_sf = ShapesFile(args.cand)
    cand_rep, cand_info = audit_single(cand_sf, args.min_straight_m, args.top)

    ref_rep = None
    risen = None
    if args.ref:
        ref_sf = ShapesFile(args.ref)
        ref_rep, ref_info = audit_single(ref_sf, args.min_straight_m, args.top)
        risen = compare_risen(ref_sf, ref_info, cand_sf, cand_info, args.min_straight_m, args.rise_ratio)
        ref_sf.close()
    cand_sf.close()

    def print_rep(label, rep):
        d = rep['distinct_hops']
        p = rep['pattern_hops']
        print(f"=== {label} ({rep['schema']}, min_straight >= {rep['min_straight_m']} m) ===")
        print(f"  Distinct hops: {d['total']:,} total, {d['non_straight']:,} non-straight, {d['eligible']:,} >= {rep['min_straight_m']:.0f}m  |  >3x: {d['gt_3x']:,}  >5x: {d['gt_5x']:,}  >10x: {d['gt_10x']:,}")
        print(f"  Pattern hops:  {p['total']:,} total, {p['non_straight']:,} non-straight, {p['eligible']:,} >= {rep['min_straight_m']:.0f}m  |  >3x: {p['gt_3x']:,}  >5x: {p['gt_5x']:,}  >10x: {p['gt_10x']:,}")
        print(f"  Top {len(rep['worst'])} worst distinct hops:")
        for w in rep['worst']:
            print(f"    {w['ratio']:6.2f}x  {w['drawn_m']:8.1f}m / {w['straight_m']:7.1f}m  {w['kind']:<3}  pat={w['pattern_idx']:6}#{w['hop_pos']:<2}  {w['start']} -> {w['end']}")

    if ref_rep:
        print_rep('REFERENCE (main)', ref_rep)
        print()
    print_rep('CANDIDATE', cand_rep)

    if risen is not None:
        print(f"\n=== Hops whose ratio rose above {args.rise_ratio}x in candidate vs reference ({len(risen)} distinct hops) ===")
        for r in risen:
            print(
                f"  {r['ref_ratio']:5.2f}x -> {r['cand_ratio']:6.2f}x  "
                f"{r['ref_drawn_m']:7.1f}m -> {r['cand_drawn_m']:8.1f}m (straight {r['straight_m']:6.1f}m, {r['ref_kind']}->{r['cand_kind']})  "
                f"pat={r['pattern_idx']:6}#{r['hop_pos']:<2} (x{r['pattern_count']})  {r['start']} -> {r['end']}"
            )

    if args.out:
        Path(args.out).write_text(
            json.dumps({'ref': ref_rep, 'cand': cand_rep, 'risen_above_threshold': risen}, indent=2),
            encoding='utf-8',
        )


if __name__ == '__main__':
    main()
