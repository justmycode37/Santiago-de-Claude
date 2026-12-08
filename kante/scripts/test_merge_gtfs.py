#!/usr/bin/env python3
"""merge-gtfs.py on two tiny feeds: python3 -I kante/scripts/test_merge_gtfs.py"""
import csv
import io
import pathlib
import subprocess
import sys
import tempfile
import zipfile

MERGE = pathlib.Path(__file__).with_name("merge-gtfs.py")


def feed(path, start, end, files):
    files = {"feed_info.txt": "feed_start_date,feed_end_date,feed_version\n%s,%s,v%s\n" % (start, end, start), **files}
    with zipfile.ZipFile(path, "w") as z:
        for name, text in files.items():
            z.writestr(name, "﻿" + text)


def rows(z, name):
    return list(csv.DictReader(io.TextIOWrapper(z.open(name), encoding="utf-8")))


with tempfile.TemporaryDirectory() as d:
    a, b, out = (str(pathlib.Path(d, n)) for n in ("a.zip", "b.zip", "out.zip"))
    feed(a, "20251214", "20261212", {
        "stops.txt": "stop_id,stop_name\nS1,Old name\nS2,Two\n",
        "calendar.txt": "service_id,monday\nSV,1\n",
        "trips.txt": "route_id,service_id,trip_id\nR1,SV,T1\n",
        "stop_times.txt": "trip_id,stop_id\nT1,S1\n",
        "transfers.txt": "from_stop_id,to_stop_id,from_trip_id,to_trip_id,transfer_type,min_transfer_time\n"
                         "S1,S2,,,2,120\n",
    })
    feed(b, "20261213", "20271211", {
        "stops.txt": "stop_id,stop_name,platform_code\nS1,New name,\n\nS3,Three,4\n",  # (a blank line: skipped)
        "calendar.txt": "service_id,monday\nSV,0\n",
        "calendar_dates.txt": "service_id,date,exception_type\nSV,20261214,1\n",
        "trips.txt": "route_id,service_id,trip_id\nR2,SV,T2\n",
        "stop_times.txt": "trip_id,stop_id\nT2,S3\n",
        "transfers.txt": "from_stop_id,to_stop_id,from_trip_id,to_trip_id,transfer_type,min_transfer_time\n"
                         "S1,S2,,,2,300\nS2,S3,,,2,60\nS1,S2,T2,T2,2,30\n",
    })
    subprocess.run([sys.executable, "-I", str(MERGE), a, b, out], check=True)
    z = zipfile.ZipFile(out)
    info = rows(z, "feed_info.txt")[0]
    assert (info["feed_start_date"], info["feed_end_date"], info["feed_version"]) == ("20251214", "20271211", "v20251214"), info
    # one row per stop, this year's kept; a column only the next year has is added
    assert [(r["stop_id"], r["stop_name"], r["platform_code"]) for r in rows(z, "stops.txt")] == \
        [("S1", "Old name", ""), ("S2", "Two", ""), ("S3", "Three", "4")], rows(z, "stops.txt")
    # the clashing service id is renamed everywhere the next year uses it; trip and route ids that do not clash stay
    assert [r["service_id"] for r in rows(z, "calendar.txt")] == ["SV", "next:SV"]
    assert [r["service_id"] for r in rows(z, "calendar_dates.txt")] == ["next:SV"]
    assert [(r["route_id"], r["service_id"], r["trip_id"]) for r in rows(z, "trips.txt")] == \
        [("R1", "SV", "T1"), ("R2", "next:SV", "T2")]
    assert [r["trip_id"] for r in rows(z, "stop_times.txt")] == ["T1", "T2"]
    # the next year's S1→S2 stop transfer is dropped (this year has one); its new pair and trip transfer stay
    assert [(r["from_stop_id"], r["to_stop_id"], r["min_transfer_time"]) for r in rows(z, "transfers.txt")] == \
        [("S1", "S2", "120"), ("S2", "S3", "60"), ("S1", "S2", "30")]
    z.close()

    # a gap (or overlap) between the years: not joined
    feed(b, "20261220", "20271211", {"stops.txt": "stop_id\nS1\n"})
    assert subprocess.run([sys.executable, "-I", str(MERGE), a, b, out], capture_output=True).returncode == 1

print("merge-gtfs: ok")
