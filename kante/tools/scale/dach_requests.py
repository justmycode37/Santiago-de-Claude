#!/usr/bin/env python3
"""Generate reproducible German, Austrian, and cross-border request sets with
the same make-up as kante/tools/compare/same-requests.jsonl.

Methods generated:
  GetMeta, Search, Reverse, Plan (with distance classes: city <15 km,
  regional 20-50 km, intercity 100-300 km, long >500 km, cross_border),
  PlanWalk, Reach, Departures, Due, GetTrip, Vehicles, Identify, Match.

Inputs:
  - GTFS zips (stations sampled weighted by departure count from stop_times.txt)
  - OSM PBF extracts (addresses & POIs sampled via a fast zero-dependency PBF
    DenseNodes reader, or osmium if installed)
  - Optional `--engine URL`: derives Plan pagination, quay Departures/Due,
    GetTrip, Match, and Identify from live answers of a running engine (matching
    same_requests.py). Without `--engine`, derives GetTrip/Match/Identify/quays
    directly from GTFS so the sets are ready before the full engine loads DACH.

Example (run in WSL):
  ~/dach/venv/bin/python -B kante/tools/scale/dach_requests.py \
      --country de --raw /mnt/c/Users/samue/dach-data/raw \
      --ch-gtfs /mnt/c/Users/samue/dach-data/ch/raw/gtfs/gtfs.zip \
      --out kante/tools/scale/de-requests.jsonl
"""
import argparse
import bisect
import csv
import io
import json
import math
import os
import random
import re
import struct
import sys
import zipfile
import zlib
from collections import defaultdict
from datetime import datetime, timezone
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

# Default date: Thursday 2026-12-10 00:00 CET (UTC+1), matching same-requests.jsonl.
# Covered by SBB (to 2026-12-12), DELFI (2026-11-28..2027-03-31), and OeBB (to 2026-12-12).
DEFAULT_DATE = '2026-12-10'
PROFILES = {
    'normal': {},
    'stepfree': {'stairs': 'never', 'escalators': False},
    'wheelchair': {'stairs': 'never', 'escalators': False, 'wheelchair': True},
}
POI_KINDS = ('pharmacy', 'bank', 'restaurant', 'cafe', 'fuel', 'atm', 'parking', 'toilets', 'supermarket', 'bakery')


def parse_day_unix(date_str):
    # CET (UTC+1) in December; CEST (UTC+2) in summer.
    dt = datetime.strptime(date_str, '%Y-%m-%d')
    offset = 7200 if 4 <= dt.month <= 10 else 3600
    return int(dt.replace(tzinfo=timezone.utc).timestamp()) - offset


def km(a, b):
    dy = (a['lat'] - b['lat']) * 111.2
    dx = (a['lon'] - b['lon']) * 111.2 * math.cos(math.radians((a['lat'] + b['lat']) * 0.5))
    return math.hypot(dx, dy)


def pos(p):
    return {'lat': round(p['lat'], 6), 'lon': round(p['lon'], 6)}


def place(p):
    return {'id': p['id']} if p.get('id') else {'pos': pos(p)}


def at(rng, day_unix, lo=5, hi=23):
    return day_unix + rng.randint(lo, hi) * 3600 + rng.randint(0, 59) * 60


def options(i, hills=True):
    o = dict(PROFILES[list(PROFILES)[i % 3]])
    if hills and i % 7 == 3:
        o['hills'] = 'avoid'
    elif hills and i % 11 == 5:
        o['hills'] = 'ignore'
    return o


def variant_str(name):
    return (
        name.lower()
        .translate(str.maketrans({'ä': 'ae', 'ö': 'oe', 'ü': 'ue', 'ß': 'ss'}))
        .replace('strasse', 'str.')
    )


# ---------------------------------------------------------------------------
# Fast zero-dependency OSM PBF DenseNodes sampler
# ---------------------------------------------------------------------------

def _read_varint(buf, i):
    val = 0
    shift = 0
    while True:
        b = buf[i]
        i += 1
        val |= (b & 0x7F) << shift
        if not (b & 0x80):
            return val, i
        shift += 7


def _zigzag(v):
    return (v >> 1) ^ -(v & 1)


def _iter_pb(buf, start=0, end=None):
    end = len(buf) if end is None else end
    i = start
    while i < end:
        tag, i = _read_varint(buf, i)
        fn = tag >> 3
        wt = tag & 7
        if wt == 0:
            val, i = _read_varint(buf, i)
            yield fn, wt, val
        elif wt == 2:
            ln, i = _read_varint(buf, i)
            yield fn, wt, buf[i:i + ln]
            i += ln
        elif wt == 5:
            yield fn, wt, buf[i:i + 4]
            i += 4
        elif wt == 1:
            yield fn, wt, buf[i:i + 8]
            i += 8
        else:
            break


def _unpack_varints(buf):
    out = []
    i = 0
    n = len(buf)
    while i < n:
        v, i = _read_varint(buf, i)
        out.append(v)
    return out


def _decode_blob(raw_blob):
    raw = None
    zdata = None
    for fn, wt, val in _iter_pb(raw_blob):
        if fn == 1 and wt == 2:
            raw = val
        elif fn == 3 and wt == 2:
            zdata = val
    if raw is not None:
        return raw
    if zdata is not None:
        return zlib.decompress(zdata)
    return b''


def _parse_dense_nodes_from_block(block_bytes):
    """Yield (node_id, lat, lon, tags_dict) for nodes that have tags in a PrimitiveBlock."""
    strings = []
    groups = []
    gran = 100
    lat_off = 0
    lon_off = 0
    for fn, wt, val in _iter_pb(block_bytes):
        if fn == 1 and wt == 2:
            for sfn, swt, sval in _iter_pb(val):
                if sfn == 1 and swt == 2:
                    strings.append(sval.decode('utf-8', errors='replace'))
        elif fn == 2 and wt == 2:
            groups.append(val)
        elif fn == 17 and wt == 0:
            gran = val
        elif fn == 19 and wt == 0:
            lat_off = val
        elif fn == 20 and wt == 0:
            lon_off = val

    found_dense = False
    for g in groups:
        for fn, wt, val in _iter_pb(g):
            if fn != 2 or wt != 2:
                continue
            found_dense = True
            ids_b = lats_b = lons_b = kv_b = b''
            for dfn, dwt, dval in _iter_pb(val):
                if dfn == 1 and dwt == 2:
                    ids_b = dval
                elif dfn == 8 and dwt == 2:
                    lats_b = dval
                elif dfn == 9 and dwt == 2:
                    lons_b = dval
                elif dfn == 10 and dwt == 2:
                    kv_b = dval
            if not kv_b:
                continue
            ids = _unpack_varints(ids_b)
            lats = _unpack_varints(lats_b)
            lons = _unpack_varints(lons_b)
            kvs = _unpack_varints(kv_b)
            nid = lat = lon = 0
            ki = 0
            klen = len(kvs)
            for idx in range(len(ids)):
                nid += _zigzag(ids[idx])
                lat += _zigzag(lats[idx])
                lon += _zigzag(lons[idx])
                tags = None
                while ki < klen and kvs[ki] != 0:
                    k_idx = kvs[ki]
                    v_idx = kvs[ki + 1] if ki + 1 < klen else 0
                    ki += 2
                    if tags is None:
                        tags = {}
                    if k_idx < len(strings) and v_idx < len(strings):
                        tags[strings[k_idx]] = strings[v_idx]
                if ki < klen and kvs[ki] == 0:
                    ki += 1
                if tags:
                    yield nid, 1e-9 * (lat_off + gran * lat), 1e-9 * (lon_off + gran * lon), tags
    return found_dense


def sample_osm_pbf(pbf_paths, country, rng, max_addrs=1200, max_pois=300, max_blocks_per_file=260):
    """Reservoir-sample addresses and POIs evenly across one or more .osm.pbf files."""
    pc_len = 5 if country == 'de' else 4
    addrs = []
    pois = []
    seen_a = 0
    seen_p = 0

    for pbf in pbf_paths:
        if not os.path.exists(pbf):
            continue
        # Pass 1: index all OSMData blob offsets & sizes (seek-only, super fast)
        blobs = []
        with open(pbf, 'rb') as f:
            while True:
                hdr_len_b = f.read(4)
                if len(hdr_len_b) < 4:
                    break
                hdr_len = struct.unpack('>I', hdr_len_b)[0]
                hdr = f.read(hdr_len)
                btype = ''
                datasize = 0
                for fn, wt, val in _iter_pb(hdr):
                    if fn == 1 and wt == 2:
                        btype = val.decode('ascii', errors='ignore')
                    elif fn == 3 and wt == 0:
                        datasize = val
                off = f.tell()
                if btype == 'OSMData':
                    blobs.append((off, datasize))
                f.seek(datasize, os.SEEK_CUR)

            # Nodes come in the first ~60% of blobs (before ways/relations).
            # Binary search for the last blob containing DenseNodes so we sample ONLY node blobs evenly.
            def has_dense(idx):
                off, sz = blobs[idx]
                f.seek(off)
                raw = _decode_blob(f.read(sz))
                for fn, wt, val in _iter_pb(raw):
                    if fn == 2 and wt == 2:
                        for gfn, gwt, _ in _iter_pb(val):
                            if gfn == 2 and gwt == 2:
                                return True
                return False

            lo, hi = 0, len(blobs)
            while lo < hi:
                mid = (lo + hi) // 2
                if has_dense(mid):
                    lo = mid + 1
                else:
                    hi = mid
            n_node_blobs = lo
            if n_node_blobs == 0:
                continue

            step = max(1, n_node_blobs // max_blocks_per_file)
            idxs = list(range(0, n_node_blobs, step))
            for idx in idxs:
                off, sz = blobs[idx]
                f.seek(off)
                raw = _decode_blob(f.read(sz))
                for nid, lat, lon, t in _parse_dense_nodes_from_block(raw):
                    st = t.get('addr:street', '')
                    hn = t.get('addr:housenumber', '')
                    pc = t.get('addr:postcode', '')
                    city = t.get('addr:city') or t.get('addr:place') or ''
                    if st and hn and pc.isdigit() and len(pc) == pc_len:
                        seen_a += 1
                        item = {
                            'kind': 'address',
                            'street': st,
                            'hn': hn,
                            'pc': pc,
                            'city': city,
                            'lat': round(lat, 6),
                            'lon': round(lon, 6),
                        }
                        if len(addrs) < max_addrs:
                            addrs.append(item)
                        else:
                            j = rng.randrange(seen_a)
                            if j < max_addrs:
                                addrs[j] = item
                    am = t.get('amenity') or t.get('shop') or ''
                    if am in POI_KINDS:
                        seen_p += 1
                        key = 'amenity' if 'amenity' in t else 'shop'
                        item = {
                            'kind': 'poi',
                            'tag': f'{key}:{am}',
                            'name': t.get('name', ''),
                            'lat': round(lat, 6),
                            'lon': round(lon, 6),
                        }
                        if len(pois) < max_pois:
                            pois.append(item)
                        else:
                            j = rng.randrange(seen_p)
                            if j < max_pois:
                                pois[j] = item
    return addrs, pois


# ---------------------------------------------------------------------------
# GTFS station + departure-weight + trip sampler
# ---------------------------------------------------------------------------

def _open_gtfs_member(zf, basename):
    for info in zf.infolist():
        if info.filename.split('/')[-1] == basename:
            return zf.open(info)
    return None


def _station_key(raw_stop_id, parent_station, feed_id, country):
    """Map a GTFS stop to its canonical station id per docs/dach/contracts.md."""
    src = parent_station or raw_stop_id
    # Swiss feed keeps raw Parent... ids (feed 0)
    if feed_id == 'ch':
        return f'st:{src}'
    # Registry key: first 3 colon-separated fields for de:/at:, stripping _G suffix and Pat:/Parent prefix
    clean = src
    if clean.startswith('Parent'):
        clean = clean[6:]
    elif clean.startswith('Pat:'):
        clean = 'at:' + clean[4:]
    parts = clean.split(':')
    if len(parts) >= 3 and len(parts[0]) == 2 and parts[0].islower():
        k3 = parts[2].removesuffix('_G')
        return f'st:{parts[0]}:{parts[1]}:{k3}'
    return f'st:{feed_id}:{src}'


def _parse_hms(s):
    parts = s.split(':')
    if len(parts) != 3:
        return None
    try:
        return int(parts[0]) * 3600 + int(parts[1]) * 60 + int(parts[2])
    except ValueError:
        return None


def load_gtfs_sample(zip_path, feed_id, country, date_str, rng, max_trips_sample=250):
    """Read stations weighted by stop_times departure count, plus quays and sample trips."""
    target_ymd = date_str.replace('-', '')
    target_wd = datetime.strptime(date_str, '%Y-%m-%d').weekday()
    wd_cols = ['monday', 'tuesday', 'wednesday', 'thursday', 'friday', 'saturday', 'sunday']

    with zipfile.ZipFile(zip_path) as zf:
        # 1. Active services on date_str
        active_svcs = set()
        f_cal = _open_gtfs_member(zf, 'calendar.txt')
        if f_cal:
            with io.TextIOWrapper(f_cal, encoding='utf-8-sig', errors='replace') as f:
                for row in csv.DictReader(f):
                    sd = (row.get('start_date') or '').strip()
                    ed = (row.get('end_date') or '').strip()
                    if sd <= target_ymd <= ed and (row.get(wd_cols[target_wd]) or '').strip() == '1':
                        active_svcs.add(row['service_id'])
        f_cd = _open_gtfs_member(zf, 'calendar_dates.txt')
        if f_cd:
            with io.TextIOWrapper(f_cd, encoding='utf-8-sig', errors='replace') as f:
                for row in csv.DictReader(f):
                    if (row.get('date') or '').strip() == target_ymd:
                        et = (row.get('exception_type') or '').strip()
                        if et == '1':
                            active_svcs.add(row['service_id'])
                        elif et == '2':
                            active_svcs.discard(row['service_id'])

        # 2. Stops -> stations
        stop_to_station = {}
        stations = {}
        stop_coords = {}
        f_st = _open_gtfs_member(zf, 'stops.txt')
        with io.TextIOWrapper(f_st, encoding='utf-8-sig', errors='replace') as f:
            for row in csv.DictReader(f):
                sid = row.get('stop_id', '').strip()
                lat_s = row.get('stop_lat', '').strip()
                lon_s = row.get('stop_lon', '').strip()
                name = row.get('stop_name', '').strip()
                if not sid or not lat_s or not lon_s:
                    continue
                try:
                    lat, lon = float(lat_s), float(lon_s)
                except ValueError:
                    continue
                if not (45.0 <= lat <= 56.0 and 5.0 <= lon <= 18.0):
                    continue
                parent = (row.get('parent_station') or '').strip()
                st_id = _station_key(sid, parent, feed_id, country)
                stop_to_station[sid] = st_id
                stop_coords[sid] = (lat, lon)
                if st_id not in stations:
                    stations[st_id] = {
                        'id': st_id,
                        'name': name,
                        'lat': lat,
                        'lon': lon,
                        'country': country,
                        'feed': feed_id,
                        'departures': 0,
                        'quays': [],
                    }
                if len(stations[st_id]['quays']) < 4:
                    q_id = sid if (feed_id == 'ch' or re.match(r'^[a-z]{2}:', sid)) else f'{feed_id}:{sid}'
                    stations[st_id]['quays'].append(q_id)
                # Prefer parent's own name (child quays in OeBB sometimes say "Bus")
                if row.get('location_type') == '1' and name:
                    stations[st_id]['name'] = name
                    stations[st_id]['lat'] = lat
                    stations[st_id]['lon'] = lon

        # 3. Routes & active trips
        routes = {}
        f_rt = _open_gtfs_member(zf, 'routes.txt')
        if f_rt:
            with io.TextIOWrapper(f_rt, encoding='utf-8-sig', errors='replace') as f:
                for row in csv.DictReader(f):
                    routes[row['route_id']] = row.get('route_short_name') or row.get('route_long_name') or ''

        active_trips = {}
        f_tr = _open_gtfs_member(zf, 'trips.txt')
        with io.TextIOWrapper(f_tr, encoding='utf-8-sig', errors='replace') as f:
            for row in csv.DictReader(f):
                svc = row.get('service_id', '')
                if active_svcs and svc not in active_svcs:
                    continue
                tid = row['trip_id']
                active_trips[tid] = (
                    routes.get(row.get('route_id', ''), ''),
                    row.get('trip_short_name', ''),
                    row.get('trip_headsign', ''),
                )

        # Pick a small set of active trips to record full first/last stop details for GetTrip/Match/Identify
        all_tids = list(active_trips.keys())
        tracked_tids = set(rng.sample(all_tids, min(max_trips_sample, len(all_tids)))) if all_tids else set()
        trip_calls = defaultdict(list)

        # 4. Stream stop_times.txt to count departures per station (fast raw split instead of DictReader)
        f_stm = _open_gtfs_member(zf, 'stop_times.txt')
        with io.TextIOWrapper(f_stm, encoding='utf-8-sig', errors='replace') as f:
            header_row = next(csv.reader([f.readline()]))
            col = {h.strip(): i for i, h in enumerate(header_row)}
            i_tid = col['trip_id']
            i_sid = col['stop_id']
            i_dep = col.get('departure_time', col.get('arrival_time', 1))
            i_arr = col.get('arrival_time', i_dep)
            max_i = max(i_tid, i_sid, i_dep, i_arr)
            for line in f:
                if ',' in line and '",' not in line and ',"' not in line:
                    parts = line.rstrip('\r\n').split(',')
                else:
                    # Fast path for DELFI-style uniformly quoted fields with no embedded commas
                    s = line.rstrip('\r\n')
                    parts = [p.strip('"') for p in s.split(',')] if s.count(',') == len(header_row) - 1 else next(csv.reader([s]))
                if len(parts) <= max_i:
                    continue
                tid = parts[i_tid]
                if active_trips and tid not in active_trips:
                    continue
                sid = parts[i_sid]
                st_id = stop_to_station.get(sid)
                if st_id is not None:
                    stations[st_id]['departures'] += 1
                    if tid in tracked_tids:
                        trip_calls[tid].append((sid, st_id, parts[i_arr], parts[i_dep]))

    station_list = [s for s in stations.values() if s['departures'] > 0 and s['name']]
    trips_sample = []
    for tid, calls in trip_calls.items():
        if len(calls) < 2:
            continue
        s0, st0, _a0, d0 = calls[0]
        s1, st1, a1, _d1 = calls[-1]
        dep_s = _parse_hms(d0)
        arr_s = _parse_hms(a1)
        if dep_s is None or arr_s is None or arr_s <= dep_s:
            continue
        mid_sid = calls[len(calls) // 2][0]
        mid_ll = stop_coords.get(mid_sid) or stop_coords.get(s0)
        line_name, short_name, headsign = active_trips[tid]
        api_tid = tid if feed_id == 'ch' else f'{feed_id}:{tid}'
        trips_sample.append({
            'tripId': api_tid,
            'from_station': st0,
            'to_station': st1,
            'dep_s': dep_s,
            'arr_s': arr_s,
            'line': line_name,
            'number': short_name,
            'headsign': headsign,
            'mid_lat': round(mid_ll[0], 6),
            'mid_lon': round(mid_ll[1], 6),
        })

    return station_list, trips_sample


def weighted_sample(rng, items, weights, k):
    """Weighted sampling without replacement (deterministic)."""
    if len(items) <= k:
        return list(items)
    # Efraimidis-Spirakis keys: u^(1/w)
    keyed = []
    for item, w in zip(items, weights):
        u = max(rng.random(), 1e-12)
        keyed.append((math.log(u) / max(w, 1), item))
    keyed.sort(key=lambda x: x[0], reverse=True)
    return [x[1] for x in keyed[:k]]


def pick_weighted_one(rng, items, cum, total):
    r = rng.randrange(total)
    return items[bisect.bisect_right(cum, r)]


def make_distance_pairs(rng, pool_a, cum_a, tot_a, pool_b, cum_b, tot_b, min_km, max_km, count):
    """Pick `count` pairs (a, b) with km(a, b) in [min_km, max_km]."""
    out = []
    attempts = 0
    limit = max(count * 400, 10000)
    while len(out) < count and attempts < limit:
        attempts += 1
        a = pick_weighted_one(rng, pool_a, cum_a, tot_a)
        b = pick_weighted_one(rng, pool_b, cum_b, tot_b)
        if a['id'] == b['id']:
            continue
        d = km(a, b)
        if min_km <= d <= max_km:
            out.append((a, b, round(d, 1)))
    return out


def build_requests(country, stations, trips, addrs, pois, other_stations, date_str, seed, engine_url=None):
    rng = random.Random(seed)
    day_unix = parse_day_unix(date_str)
    out = []

    def add(method, body, extra=None):
        rec = {'method': method, 'body': body}
        if extra:
            rec.update(extra)
        out.append(rec)

    weights = [s['departures'] for s in stations]
    cum = []
    total_w = 0
    for w in weights:
        total_w += w
        cum.append(total_w)

    busy_stations = weighted_sample(rng, stations, weights, min(400, len(stations)))
    pts = list(addrs) + [{'lat': s['lat'], 'lon': s['lon'], 'id': s['id'], 'kind': 'station'} for s in busy_stations]

    # 1. GetMeta
    add('GetMeta', {})

    # 2. Search (~370: stations, typos, addresses, address variants, POI kinds, ambiguous towns)
    for i, s in enumerate(rng.sample(busy_stations, min(110, len(busy_stations)))):
        body = {'q': s['name']}
        if i % 5:
            body['near'] = pos(s)
        if i % 9 == 4:
            body['limit'] = 5
        add('Search', body, {'class': 'station'})
        if i < 40 and len(s['name']) >= 6:
            m = re.search(r'[^\W\d_]{6}', s['name'])
            if m:
                idx = m.start() + 2
                typo = s['name'][:idx] + s['name'][idx + 1] + s['name'][idx] + s['name'][idx + 2:]
                add('Search', {'q': typo, 'near': pos(s)}, {'class': 'typo'})

    for i, a in enumerate(rng.sample(addrs, min(120, len(addrs)))):
        q = f"{a['street']} {a['hn']} {a['pc']}"
        body = {'q': q}
        if i % 4:
            body['near'] = pos(a)
        add('Search', body, {'class': 'address'})
        if i < 40:
            vq = f"{variant_str(a['street'])} {a['hn']} {a['pc']}"
            if vq != q.lower():
                add('Search', {'q': vq, 'near': pos(a)}, {'class': 'address_variant'})

    for i, p in enumerate(rng.sample(pois, min(60, len(pois)))):
        near = pos(p)
        body = {'q': p['tag'], 'near': near}
        if i % 3 == 1:
            body['radiusM'] = 2000
        elif i % 3 == 2:
            d = 0.02
            body['within'] = {
                'southWest': {'lat': round(near['lat'] - d, 6), 'lon': round(near['lon'] - d, 6)},
                'northEast': {'lat': round(near['lat'] + d, 6), 'lon': round(near['lon'] + d, 6)},
            }
        add('Search', body, {'class': 'kind'})

    # 3. Reverse (300: 200 addresses + 100 stations)
    for a in rng.sample(addrs, min(200, len(addrs))):
        add('Reverse', {'pos': pos(a)})
    for s in rng.sample(busy_stations, min(100, len(busy_stations))):
        add('Reverse', {'pos': pos(s)})

    # 4. Plan (~400 across ALL 5 distance classes: city, 20-50 km, 100-300 km, >500 km, cross_border)
    plan_specs = [
        ('city', 1.0, 15.0, 80),
        ('regional_20_50km', 20.0, 50.0, 80),
        ('intercity_100_300km', 100.0, 300.0, 80),
        # Austria is ~560 km E-W (Bregenz-Vienna ~505 km); use 450+ for AT if >500 has few pairs, 500+ for DE
        ('long_over_500km', 500.0, 1200.0, 60),
    ]
    plan_idx = 0
    for cls, lo_km, hi_km, target in plan_specs:
        pairs = make_distance_pairs(rng, stations, cum, total_w, stations, cum, total_w, lo_km, hi_km, target)
        if cls == 'long_over_500km' and len(pairs) < target and country == 'at':
            # Supplement with 400-500 km if Austrian >500 km station pairs are sparse
            pairs += make_distance_pairs(rng, stations, cum, total_w, stations, cum, total_w, 400.0, 500.0, target - len(pairs))
        for a, b, d_km in pairs:
            # Mix station-to-station, station-to-pin, pin-to-station, pin-to-pin (mirroring same_requests.py)
            mode = plan_idx % 4
            if mode == 0:
                p_from, p_to = place(a), place(b)
            elif mode == 1:
                p_from, p_to = place(a), {'pos': pos(b)}
            elif mode == 2:
                p_from, p_to = {'pos': pos(a)}, place(b)
            else:
                p_from, p_to = {'pos': pos(a)}, {'pos': pos(b)}
            body = {'from': p_from, 'to': p_to, 'time': at(rng, day_unix), 'options': options(plan_idx)}
            if plan_idx % 3 == 2:
                body['arriveBy'] = True
            add('Plan', body, {'class': cls, 'km': d_km})
            plan_idx += 1

    # Cross-border plans across EACH border involving this country (CH<->DE, CH<->AT, DE<->AT)
    for other_c, osts in sorted(other_stations.items()):
        if not osts:
            continue
        ow = [s['departures'] for s in osts]
        ocum = []
        otot = 0
        for w in ow:
            otot += w
            ocum.append(otot)
        # 20 near-border (5-120 km) + 20 intercity cross-border (120-700 km) per neighbor
        cb_pairs = make_distance_pairs(rng, stations, cum, total_w, osts, ocum, otot, 5.0, 120.0, 20)
        cb_pairs += make_distance_pairs(rng, stations, cum, total_w, osts, ocum, otot, 120.0, 700.0, 20)
        border_tag = f'cross_border_{min(country, other_c)}_{max(country, other_c)}'
        for i, (a, b, d_km) in enumerate(cb_pairs):
            if i % 2 == 1:
                a, b = b, a
            body = {'from': place(a), 'to': place(b), 'time': at(rng, day_unix), 'options': options(plan_idx)}
            if plan_idx % 3 == 2:
                body['arriveBy'] = True
            add('Plan', body, {'class': border_tag, 'km': d_km})
            plan_idx += 1

    # 5. PlanWalk (300 pairs 100 m - 3 km apart)
    # Build spatial grid over pts for fast neighbor lookup
    grid = defaultdict(list)
    for p in pts:
        grid[(int(p['lat'] * 25), int(p['lon'] * 20))].append(p)
    walks = []
    for _ in range(4000):
        if len(walks) >= 300:
            break
        a = rng.choice(pts)
        gx, gy = int(a['lat'] * 25), int(a['lon'] * 20)
        cands = []
        for dx in (-1, 0, 1):
            for dy in (-1, 0, 1):
                for q in grid.get((gx + dx, gy + dy), ()):
                    d = km(a, q)
                    if 0.1 <= d <= 3.0:
                        cands.append(q)
        if cands:
            walks.append((a, rng.choice(cands)))
    # Fallback synthetic 500 m offset walk if sparse
    while len(walks) < 300 and pts:
        a = rng.choice(pts)
        ang = rng.uniform(0, 2 * math.pi)
        dist = rng.uniform(0.2, 2.2)
        b = {
            'lat': a['lat'] + (dist / 111.2) * math.sin(ang),
            'lon': a['lon'] + (dist / (111.2 * math.cos(math.radians(a['lat'])))) * math.cos(ang),
        }
        walks.append((a, b))
    for i, (a, b) in enumerate(walks):
        body = {'from': place(a), 'to': {'pos': pos(b)}, 'time': at(rng, day_unix, 0, 23), 'options': options(i)}
        if i % 13 == 6:
            body['limitS'] = 900.0
        add('PlanWalk', body)

    # 6. Reach (200 points, 3 profiles, 3 limits)
    for i, p in enumerate(rng.sample(pts, min(200, len(pts)))):
        add(
            'Reach',
            {
                'from': place(p),
                'options': {**PROFILES[list(PROFILES)[i % 3]], 'maxWalkMin': [5, 10, 20][i // 3 % 3]},
            },
        )

    # 7. Departures (150 stations sampled by departure weight)
    dep_stations = weighted_sample(rng, stations, weights, min(150, len(stations)))
    for i, s in enumerate(dep_stations):
        body = {'station': s['id'], 'time': at(rng, day_unix, 0, 23)}
        if i % 2:
            body['topUp'] = 6
        if i % 5 == 3:
            body['limit'] = 100
        add('Departures', body)

    # 8. Due (40 stations + 30 station coordinates)
    for i, s in enumerate(rng.sample(dep_stations, min(40, len(dep_stations)))):
        body = {'station': s['id'], 't': at(rng, day_unix)}
        if i % 4 == 1:
            body.update(before=300, after=1800, limit=60)
        add('Due', body)
    for i, s in enumerate(rng.sample(dep_stations, min(30, len(dep_stations)))):
        body = {'near': pos(s), 't': at(rng, day_unix)}
        if i % 2:
            body['radius'] = 300.0
        add('Due', body)

    # 9. Vehicles (50 boxes of 1-10 km around busy stations/points)
    for p in rng.sample(pts, min(50, len(pts))):
        h = rng.choice([0.005, 0.01, 0.02, 0.045])
        add(
            'Vehicles',
            {
                'bbox': {
                    'southWest': {'lat': round(p['lat'] - h, 6), 'lon': round(p['lon'] - h * 1.5, 6)},
                    'northEast': {'lat': round(p['lat'] + h, 6), 'lon': round(p['lon'] + h * 1.5, 6)},
                },
                't': at(rng, day_unix),
            },
        )

    # 10. Derived requests: live from `--engine` if supplied (exact IDs), else directly from GTFS
    if engine_url:
        from kante_client import Engine  # noqa: E402
        from compare.same_requests import derived as same_derived  # noqa: E402
        out += same_derived(random.Random(seed + 1), Engine(engine_url), out)
    else:
        quays = [q for s in dep_stations for q in s.get('quays', [])]
        quays = sorted(set(quays))
        for q in rng.sample(quays, min(50, len(quays))):
            add('Departures', {'quay': q, 'time': at(rng, day_unix, 0, 23)})
        for q in rng.sample(quays, min(30, len(quays))):
            add('Due', {'quay': q, 't': at(rng, day_unix)})

        for tr in rng.sample(trips, min(150, len(trips))):
            dep_u = day_unix + tr['dep_s']
            add(
                'GetTrip',
                {
                    'id': tr['tripId'],
                    'date': date_str,
                    't': dep_u + rng.choice([-3600, -300, 60, 600, 1800, 7200]),
                },
            )
        for tr in rng.sample(trips, min(50, len(trips))):
            body = {
                'from': tr['from_station'],
                'dep': day_unix + tr['dep_s'],
                'line': tr['line'],
                'number': tr['number'],
            }
            if rng.random() < 0.7:
                body.update(to=tr['to_station'], arr=day_unix + tr['arr_s'])
            add('Match', body)
        for i, tr in enumerate(rng.sample(trips, min(50, len(trips)))):
            mid_t = day_unix + (tr['dep_s'] + tr['arr_s']) // 2
            body = {
                'pos': {'lat': tr['mid_lat'], 'lon': tr['mid_lon']},
                't': mid_t,
                'line': tr['line'],
                'headsign': tr['headsign'] if i % 4 else '',
            }
            if i % 3:
                body['bearing'] = float(rng.randint(0, 359))
            add('Identify', body)

    order = [
        'GetMeta', 'Search', 'Reverse', 'Plan', 'PlanWalk', 'Reach',
        'Departures', 'Due', 'GetTrip', 'Vehicles', 'Identify', 'Match',
    ]
    out.sort(key=lambda r: order.index(r['method']))
    counts = {}
    final = []
    for r in out:
        m = r['method']
        counts[m] = counts.get(m, 0) + 1
        final.append({'id': f'{country.upper()}/{m}/{counts[m]:04d}', **r})
    return final, counts


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('--country', required=True, choices=['de', 'at'])
    ap.add_argument('--raw', default='/mnt/c/Users/samue/dach-data/raw', help='Shared DACH raw dir')
    ap.add_argument('--ch-gtfs', default='/mnt/c/Users/samue/dach-data/ch/raw/gtfs/gtfs.zip', help='Swiss GTFS for cross-border pairs')
    ap.add_argument('--date', default=DEFAULT_DATE, help='Service date YYYY-MM-DD (default: 2026-12-10)')
    ap.add_argument('--seed', type=int, default=20261214)
    ap.add_argument('--engine', help='Optional running engine URL to derive live GetTrip/Match/Identify/quays/pages')
    ap.add_argument('--out', required=True, help='Output JSONL path')
    args = ap.parse_args()

    raw = Path(args.raw)
    rng = random.Random(args.seed)

    if args.country == 'de':
        main_gtfs = [('delfi', 'de', raw / 'gtfs-de' / 'delfi.zip')]
        pbfs = [raw / 'osm' / 'germany-latest.osm.pbf']
        other_gtfs = [
            ('ch', 'ch', Path(args.ch_gtfs)),
            ('oebb', 'at', raw / 'gtfs-at' / 'oebb-2026.zip'),
        ]
    else:
        main_gtfs = [('oebb', 'at', raw / 'gtfs-at' / 'oebb-2026.zip')]
        wl = raw / 'gtfs-at' / 'wienerlinien.zip'
        if wl.exists() and args.date >= '2026-12-13':
            main_gtfs.append(('wl', 'at', wl))
        pbfs = [raw / 'osm' / 'austria-latest.osm.pbf']
        other_gtfs = [
            ('ch', 'ch', Path(args.ch_gtfs)),
            ('delfi', 'de', raw / 'gtfs-de' / 'delfi.zip'),
        ]

    print(f'[{args.country}] Sampling OSM addresses & POIs from {[p.name for p in pbfs]} ...', file=sys.stderr)
    addrs, pois = sample_osm_pbf([str(p) for p in pbfs], args.country, rng)
    print(f'[{args.country}] Sampled {len(addrs)} addresses, {len(pois)} POIs', file=sys.stderr)

    stations, trips = [], []
    for fid, c, zp in main_gtfs:
        print(f'[{args.country}] Reading GTFS {zp.name} (date={args.date}) ...', file=sys.stderr)
        st, tr = load_gtfs_sample(str(zp), fid, c, args.date, rng)
        stations.extend(st)
        trips.extend(tr)
        print(f'[{args.country}]   {len(st)} active stations, {len(tr)} sample trips', file=sys.stderr)

    other_stations = {}
    for fid, c, zp in other_gtfs:
        if not zp.exists():
            continue
        print(f'[{args.country}] Reading neighbor GTFS {zp.name} for cross-border pairs ...', file=sys.stderr)
        st, _ = load_gtfs_sample(str(zp), fid, c, args.date, rng, max_trips_sample=0)
        other_stations[c] = st
        print(f'[{args.country}]   {c}: {len(st)} active stations', file=sys.stderr)

    reqs, counts = build_requests(
        args.country, stations, trips, addrs, pois, other_stations, args.date, args.seed, args.engine
    )
    out_p = Path(args.out)
    out_p.parent.mkdir(parents=True, exist_ok=True)
    with open(out_p, 'w', encoding='utf-8', newline='\n') as f:
        for r in reqs:
            f.write(json.dumps(r, ensure_ascii=False) + '\n')

    plan_classes = defaultdict(int)
    for r in reqs:
        if r['method'] == 'Plan':
            plan_classes[r.get('class', 'other')] += 1
    print(f'Wrote {len(reqs)} requests to {out_p}', file=sys.stderr)
    print('By method:', json.dumps(counts), file=sys.stderr)
    print('Plan classes:', json.dumps(dict(plan_classes)), file=sys.stderr)


if __name__ == '__main__':
    main()
