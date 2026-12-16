# The running engine, asked what the deploy scripts need to know: by the release's own `kante probe` (gRPC-Web,
# kante/proto), or, for a release from before the protobuf API (one gone back to), by its JSON API, the answer put
# into the same key=value lines. Sourced by deploy.sh, status.sh and refresh-data.sh; needs ROOT and PORT.

# The release in place (or the kante binary $1) has `kante probe` (its usage names it).
has_probe() { [[ $("${1:-$ROOT/current/kante}" 2>&1) == *'kante probe'* ]]; }

# The engine's meta, as `kante probe --meta` prints it (valid_from=…, trips=…, sloped_edges=…, features=a,b,…);
# nothing when it does not answer. Asked with the release's own probe, or with the kante binary $1 (deploy.sh asks
# with the new release's, whose probe prints what an older one may not, such as the features).
engine_meta() {
  local bin=${1:-$ROOT/current/kante}
  if has_probe "$bin" && "$bin" probe --url "http://127.0.0.1:$PORT" --meta 2>/dev/null; then
    :
  else
    curl -fsS -m 5 "http://127.0.0.1:$PORT/api/meta" 2>/dev/null | python3 -c '
import json, sys
m = json.load(sys.stdin); c = m.get("counts") or {}; r = m.get("realtime") or {}
for k, v in [("valid_from", m.get("validFrom")), ("valid_to", m.get("validTo")), ("stations", c.get("stations", 0)),
             ("trips", c.get("trips", 0)), ("doors", c.get("doors", 0)), ("register_doors", c.get("registerDoors", 0)),
             ("sloped_edges", c.get("slopedEdges", 0)), ("realtime_enabled", int(bool(r.get("enabled")))),
             ("realtime_trips", r.get("trips") or 0), ("realtime_updated_at", r.get("updatedAt") or ""),
             ("realtime_error", r.get("error")), ("commit", m.get("commit")),
             ("regions", ",".join(x.get("id", "") for x in (m.get("regions") or []) if x.get("id"))),
             ("features", ",".join(m.get("features") or []))]:
    print("%s=%s" % (k, " ".join(str("" if v is None else v).splitlines())))' 2>/dev/null
  fi
}

# How many places a search for $1 finds, as `results=N`; nothing when the engine does not answer.
engine_search() {
  if has_probe; then
    "$ROOT/current/kante" probe --url "http://127.0.0.1:$PORT" --search "$1" 2>/dev/null
  else
    curl -fsS -m 10 -G --data-urlencode "q=$1" "http://127.0.0.1:$PORT/api/search" 2>/dev/null \
      | python3 -c 'import json,sys; print("results=%d" % len(json.load(sys.stdin)["results"]))' 2>/dev/null
  fi
}

# A key's value in such lines (on stdin).
meta_field() { sed -n "s/^$1=//p"; }
