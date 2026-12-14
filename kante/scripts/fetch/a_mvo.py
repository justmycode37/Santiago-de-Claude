#!/usr/bin/env python3
"""One data set of Mobilitätsverbünde Österreich (data.mobilitaetsverbuende.at), fetched with the host's account.

    a_mvo.py --id 66 --dest raw/at/gtfs/mvo-rail.zip --year 2027 --secrets data/secrets [--refresh 1]

The catalogue is public and says which file is a data set's now (a version of a timetable year). The file itself
needs a bearer token: KANTE_MVO_TOKEN, or one asked for with KANTE_MVO_USER and KANTE_MVO_PASSWORD (Keycloak's
password grant, client `dbp-public-ui`), or the same from <secrets>/mvo.json (`{"token": …}` or
`{"user": …, "password": …}`). The account's details go to the portal's own two hosts and nowhere else: not to a
redirect's target, not into a message.

Writes <dest>.part and <dest>.part.url (the version it is); the caller checks the download and moves both in.

Exit status: 0 fetched; 3 the file there is the data set's version now (nothing fetched); 4 no account; 5 the
account has not accepted the data licence (the portal answers the file request with 451 then); 1 anything else
(said on stderr).

Run against the portal on 14 December 2026: the token by password grant and the download of the nine timetable
sets, the stop register (46) and the transfer points (21). The answer 451 was met there, before the licence was
accepted; the other failures are tested against a stand-in only (scripts/test_a_mvo.py).
"""
import argparse
import json
import os
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

API = os.environ.get("KANTE_MVO_API", "https://data.mobilitaetsverbuende.at/api/public/v1")
AUTH = os.environ.get("KANTE_MVO_AUTH", "https://user.mobilitaetsverbuende.at/auth/realms/dbp-public/protocol/openid-connect/token")
CLIENT = "dbp-public-ui"
MAX_SECONDS = int(os.environ.get("KANTE_MVO_MAX_SECONDS", "1800"))
MAX_BYTES = 2_000_000_000


class NoAuthOnRedirect(urllib.request.HTTPRedirectHandler):
    """A redirect to another host is followed without the token."""

    def redirect_request(self, req, fp, code, msg, headers, newurl):
        new = super().redirect_request(req, fp, code, msg, headers, newurl)
        if new is not None and urllib.parse.urlsplit(newurl).netloc != urllib.parse.urlsplit(req.full_url).netloc:
            new.remove_header("Authorization")
            new.unredirected_hdrs.pop("Authorization", None)
        return new


def opener():
    return urllib.request.build_opener(NoAuthOnRedirect)


def credentials(secrets):
    """(token, user, password), each None where not given: the environment first, then <secrets>/mvo.json."""
    token, user, password = (os.environ.get(k) or None for k in ("KANTE_MVO_TOKEN", "KANTE_MVO_USER", "KANTE_MVO_PASSWORD"))
    if not token and not (user and password):
        try:
            with open(os.path.join(secrets, "mvo.json"), encoding="utf-8") as f:
                d = json.load(f)
            token, user, password = d.get("token") or None, d.get("user") or None, d.get("password") or None
        except (OSError, ValueError):
            pass
    return token, user, password


def version_now(data_set, year, agent):
    """The data set's version to fetch: (year, version id, file name), of the timetable year in force where it has
    one, else of its newest year."""
    req = urllib.request.Request(API + "/data-sets?tagFilterModeInclusive=false", headers={"User-Agent": agent, "Accept": "application/json"})
    with opener().open(req, timeout=60) as r:
        catalogue = json.load(r)
    found = [d for d in catalogue if str(d.get("id")) == str(data_set)]
    if not found:
        raise RuntimeError(f"the catalogue has no data set {data_set}")
    versions = [v for v in found[0].get("activeVersions") or [] if v.get("active") and not (v.get("dataSetVersion") or {}).get("deleted")]
    if not versions:
        raise RuntimeError(f"data set {data_set} has no version now")
    pick = [v for v in versions if str(v.get("year")) == str(year)] or sorted(versions, key=lambda v: str(v.get("year")))[-1:]
    v = pick[0]
    dsv = v.get("dataSetVersion") or {}
    name = (dsv.get("file") or {}).get("originalName") or ""
    return str(v.get("year")), str(dsv.get("id") or ""), name


def token_for(user, password, agent):
    body = urllib.parse.urlencode({"client_id": CLIENT, "grant_type": "password", "username": user, "password": password}).encode()
    req = urllib.request.Request(AUTH, data=body, headers={"User-Agent": agent, "Content-Type": "application/x-www-form-urlencoded", "Accept": "application/json"})
    try:
        with urllib.request.build_opener(NoRedirect).open(req, timeout=60) as r:
            token = json.load(r).get("access_token")
    except urllib.error.HTTPError as e:
        raise RuntimeError(f"the portal gave no token (status {e.code}): is the account's name and password right?") from None
    if not token:
        raise RuntimeError("the portal's answer has no token")
    return token


class NoRedirect(urllib.request.HTTPRedirectHandler):
    """The account's name and password are sent to the portal's sign-in host only."""

    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


class LicenceNotAccepted(RuntimeError):
    pass


LICENCE = (
    "the portal refuses the file (451): the account has not accepted the data licence. Log in at "
    "https://data.mobilitaetsverbuende.at, open the data set and accept \"Datenlizenz Mobilitätsverbünde Österreich\"; "
    "one acceptance covers every data set"
)


def download(url, token, dest, agent):
    req = urllib.request.Request(url, headers={"User-Agent": agent, "Authorization": "Bearer " + token})
    deadline = time.monotonic() + MAX_SECONDS
    size = 0
    try:
        with opener().open(req, timeout=120) as r, open(dest, "wb") as f:
            while True:
                chunk = r.read(1 << 20)
                if not chunk:
                    break
                size += len(chunk)
                if size > MAX_BYTES:
                    raise RuntimeError("more than 2 GB: not a timetable")
                if time.monotonic() > deadline:
                    raise RuntimeError(f"not fetched within {MAX_SECONDS} s")
                f.write(chunk)
    except urllib.error.HTTPError as e:
        if e.code == 451:
            raise LicenceNotAccepted(LICENCE) from None
        hint = ": the token is not accepted (run out, or not this account's?)" if e.code in (401, 403) else ""
        raise RuntimeError(f"status {e.code} for the file{hint}") from None
    return size


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--id", required=True)
    ap.add_argument("--dest", required=True)
    ap.add_argument("--year", required=True)
    ap.add_argument("--secrets", required=True)
    ap.add_argument("--agent", default="kante-prototype/0.1")
    ap.add_argument("--refresh", default="0")
    a = ap.parse_args()

    token, user, password = credentials(a.secrets)
    if not token and not (user and password):
        return 4
    have = os.path.exists(a.dest) and os.path.getsize(a.dest) > 0
    if have and a.refresh != "1":
        return 3
    try:
        year, version, name = version_now(a.id, a.year, a.agent)
        mark = f"data set {a.id}, {year}, version {version}, {name}"
        try:
            with open(a.dest + ".url", encoding="utf-8") as f:
                if have and f.read().strip() == mark:
                    return 3
        except OSError:
            pass
        if not token:
            token = token_for(user, password, a.agent)
        print(f"fetch {a.dest} ({name or mark})")
        download(f"{API}/data-sets/{urllib.parse.quote(str(a.id))}/{urllib.parse.quote(year)}/file", token, a.dest + ".part", a.agent)
        with open(a.dest + ".part.url", "w", encoding="utf-8") as f:
            f.write(mark + "\n")
        return 0
    except (RuntimeError, urllib.error.URLError, OSError, ValueError) as e:
        print(f"error: data set {a.id}: {e}", file=sys.stderr)
        for p in (a.dest + ".part", a.dest + ".part.url"):
            try:
                os.remove(p)
            except OSError:
                pass
        return 5 if isinstance(e, LicenceNotAccepted) else 1


if __name__ == "__main__":
    sys.exit(main())
