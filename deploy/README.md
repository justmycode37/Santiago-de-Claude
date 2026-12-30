# Hosting the Kante engine

Scripts that run the engine in `engine/` on a Linux machine and redeploy it when `main` changes. Everything runs as systemd user services of one user and
lives in `~/kante-host`.

| Service | What it does |
|---|---|
| `kante-engine.service` | The engine, on `127.0.0.1:8080` only |
| `kante-tunnel.service` | `cloudflared`, gives the engine its public HTTPS address |
| `kante-deploy.timer` | Every two minutes, runs `deploy.sh` |
| `kante-due-archive.service` | Not enabled by `deploy.sh --install`: `systemctl --user enable --now kante-due-archive.service`. Keeps what the engine's `Due` says at the bus and tram stops of six city centres, every minute, in `~/kante-host/due-archive` (28 days), for `engine/tools/measure/ist_daten_hops.py compare`. Needs `python3-protobuf` (Debian's 3.21 will do): while it is enabled without it, every deploy logs an error that says so and exits 3. `deploy.sh` restarts it when its code changes |
| `kante-data.timer` | Daily at 02:30 Swiss time, runs `deploy.sh --refresh-data`: new timetable (Mondays, Thursdays and when a timetable year starts; every night in the 30 days before one starts, until the engine has the next year joined), learned travel times (Mondays), the terrain model (once, and a release with it when the running one has no slopes; one the build cannot read is removed and fetched again after a week) |

## Our server

All three apps ask one server, at the address in [`shared/server.json`](../shared/server.json) (try `GetMeta`). It is
the team's own: one always-on Linux machine, `lapdell1`. Everything in this file runs there as the user `kante`. It
follows `main` by itself, and builds, checks and switches to each release as described under
[What a deploy does](#what-a-deploy-does). A Cloudflare tunnel leads from the public address to its `127.0.0.1:8080`.
Cloudflare decrypts the requests it carries, and the apps' privacy notices say so.

**When it follows `main` no longer**, look at `journalctl _SYSTEMD_USER_UNIT=kante-deploy.service`. A git command that
was killed can leave an empty `.lock` file in `~/kante-host/repo/.git`, and every fetch after it fails. Remove it when no
git runs there. If the checkout is so old that its folders have moved since, check out `origin/main` by hand first: the
old script would look for the engine in its old place, and not try that commit again.

## With two machines

The apps do not ask this one now. A building machine and an always-on server can share the work:

- **The building machine**, a Windows PC, on which everything in this file runs in WSL (Ubuntu) as the user `kante`. It
  follows `main` and builds, checks and runs each release as described below. Nothing leads to it from outside.
- **The always-on server**, a small Linux machine, runs what the building machine has finished. It builds nothing.
  Tailscale Funnel leads from the public address to its `127.0.0.1:8480` and nowhere else.

How a release gets from the one to the other (`bash deploy/test_server.sh` checks it without either):

1. `host/send.sh` looks every minute whether the release that runs on the building machine has proved itself and is not
   on the server yet. It sends only what differs, without the live-data keys. The only file sent from the build cache is `timetable.bin`. Search, walking, shape and doorway indexes stay with the packer. A new occupancy forecast or new travel
   times go over the same way, without a new release.
2. `server/receive.sh` starts it there as a trial beside the running one (`kante@next`, port 8479, no live data).
   Startup checks the timetable, packed metadata and client files (`server/check.sh`).
3. Only then the server switches to it (`kante@current`, some seconds without an answer), and goes back to the one before
   when it does not answer. After a power cut in the middle of a switch the server starts with the one before
   (`server/kante-back.service`).
4. Only a successful switch counts as delivered. When space runs short or systemd reports an out-of-memory kill or
   resource failure, the sender tries again after 10 minutes, then 30 minutes, then 2 hours. After that, or for a bad
   release, it waits for the next release. New forecasts can still go through. A lost connection is tried next minute.
   For a manual retry, empty `/var/lib/kante-send/release-refused` on the building machine (or `data-refused` for data).

**When the building machine is off**, the server keeps what it has and goes on, live data included: no update comes, and
nothing breaks before the timetable ends. When it is on again, it builds what is new on `main` and sends it.
**When the server is off**, the apps answer by themselves, by the timetable and with the map they have loaded.

What keeps the server's other work and the home network safe:

- **Little may be used:** 4 GB of memory for all of it (`server/kante.slice`), little of the processor when others want
  it, and it is the first to go when the machine runs out of memory. On the disk everything is in one file,
  `/var/lib/kante.img`, which takes what is used of it and never more than 12 GB; nothing new is taken in when the machine
  has less than 8 GB free.
- **Little may be done** (`server/kante@.service`): the engine's user `kante` writes only its counts,
  sees no home folder and cannot become root. The releases are another user's, `kante-in`, who takes them in. It connects only to HTTPS addresses in the internet (`server/net.nft`), not to
  the machine's other services, the home network or the tailnet.
- **The building machine's key** does one thing: hand over a release (`server/receive.sh`), from that machine's address
  only. What is built from `main` cannot reach the key, nor can what copies the releases: only an agent has it
  (`host/kante-send-agent.service`).
- **What is on `main` runs there**, and can read the keys to the live data.
- **Too many questions** of one asker are refused (`limits.rs`): 24 concurrent RPCs and 64 concurrent files, each until its last byte is through; 30 train formations not asked for
  before, then ten a minute; no question over 64 kB. Who asks is the last address in `X-Forwarded-For`, which the proxy
  in front writes. A question without it comes from this machine and is not counted: nothing else may lead to the port.
- **More than about 300 questions in the same instant** (measured from outside, all askers together, while the server ran
  in WSL): Tailscale answers some with 502 before they reach the engine. A cold client may have to retry downloading its timetable.
- **Many new connections at once** wait at Tailscale's entrance too: of 200 from one computer, 60 at a time, a quarter did
  not get through within 15 seconds, the same on both machines (28 Dec 2026). An app needs one or two and keeps them.

Live-data keys allow 2 requests a minute (SIRI-ET) and 5 (GTFS-RT); a running engine makes one and two. So only the
server has the keys, not the building machine.

### Day to day

```sh
systemctl status kante@current           # on the server: does it run, how much memory does it take
journalctl -u kante@current -f           # its log (with sudo)
readlink /var/lib/kante/current          # which release it is
journalctl -u kante-send -n 20           # on the building machine: what was sent
journalctl -u kante-watch -u kante-probe -n 20  # on the server: checks and notification failures
```

To go back by hand, on the server as root: `ln -sfn releases/<older> /var/lib/kante/current && systemctl restart
kante@current`. The next release that is sent replaces it.

### Setting it up again

The building machine, in WSL as root (`wsl -d Ubuntu -u root`):

```sh
useradd --system --create-home --home-dir /var/lib/kante --shell /bin/bash kante
d=/etc/systemd/system/user@$(id -u kante).service.d; mkdir -p $d
cp <checkout>/deploy/host/shut-in.conf $d/ && systemctl daemon-reload
loginctl enable-linger kante
```

Then as that user (`systemd-run --user -M kante@ --pty bash` starts inside of what shuts it in; `su` does not) Rust and the
engine as under "Setting up a machine", with `KANTE_PORT=8480 … --install --no-tunnel`. Its processor may know more than
the server's: then add `RUSTFLAGS="-C target-cpu=x86-64-v3"` to `~/kante-host/config.env` and run `deploy.sh --force`,
or the server refuses what is built. WSL stops
when nothing on Windows uses it: a task of the Task Scheduler, "at log on", with `wsl.exe -d Ubuntu --exec sleep
infinity`, keeps it running.

What sends, as root there as well (`<server>` is its address in the tailnet, `100.…`):

```sh
useradd --system --user-group --no-create-home --shell /usr/sbin/nologin kante-send
install -d -g kante-send -m 750 /etc/kante-send && cd /etc/kante-send
echo <server> >server && ssh-keygen -q -t ed25519 -N '' -C kante-send -f key && ssh-keyscan -t ed25519 <server> >known_hosts
chmod 644 server known_hosts && cat key.pub       # compare known_hosts with the server's /etc/ssh/ssh_host_ed25519_key.pub
cd <checkout>/deploy/host && install -D -m 755 -t /usr/local/lib/kante-send send.sh
install -m 644 kante-send.{service,timer} kante-send-agent.service /etc/systemd/system/
mkdir -p /etc/systemd/system/kante-send.service.d
printf '[Service]\nIPAddressAllow=%s\n' <server> >/etc/systemd/system/kante-send.service.d/server.conf
systemctl daemon-reload && systemctl enable --now kante-send.timer
```

The server: copy `deploy/server` there and, as root, run `setup.sh '<key.pub>' <the building machine's address in the
tailnet>`. The keys to the live data go into `/var/lib/kante/secrets/otd.json` (below; root's, group `kante`, mode 640). Then
`tailscale funnel --bg --https=10000 http://127.0.0.1:8480` makes it public, and `tailscale funnel --https=10000 off` takes
it off the net again. What root owns there is not updated by a release: after a change in `deploy/server` run `setup.sh`
again, after one in `deploy/host/send.sh` or its units copy them again.

### Turning on alerts

The always-on server reports to a monitor **on another machine**, so even a power cut can reach someone. This needs
one-time setup. The building machine keeps its existing network restrictions and may be off.

1. In [Healthchecks](https://healthchecks.io/docs/http_api/) or a compatible installation, create four checks named
   `answer`, `live`, `room`, and `release`. Use a two-minute period and three minutes of grace. Attach and test an
   email or other notification channel for **each** check, including recovery.
2. On the server as root, create `/etc/kante/watch` (mode 700). In it put each check's HTTPS ping URL in a file with
   its name (root, mode 600, one URL per file, no query string or trailing slash). Keep these URLs private.
3. Update the server with `setup.sh` as above, then install the new sender. If the files were added after setup, run
   `systemctl enable --now kante-watch.timer`. Check that all four pings arrive. On an upgrade, compare the sender's
   `/var/lib/kante-send/release` with the server's `current` link. If the old sender marked a refusal as delivered,
   empty that sender file once to retry.

Each minute `kante-probe` asks the local engine for its timetable and the combined live update time. It passes only
the check time and a freshness flag to `kante-watch`, which alone gets the URLs. No valid answer stops the `answer`
and `live` pings. Disabled, missing or over-five-minute-old live data stops `live`. A short restart fits in the grace
period. This checks the engine locally, so a failure confined to the public proxy needs an outside uptime check.

Below 3 GB free in the image or 8 GB on the machine, `room` reports failure directly. A failed trial or switch does
the same for `release` until a successful switch. The monitor gets a failure even if the next switch succeeded while
delivery was down. A missing ping also alerts if the machine or notifier stops. No logs or engine output are sent.

## Setting up a machine

Use a user made only for this. The watcher builds and runs whatever is on `main`, so anyone who can push
to `main` can run code as that user.

```sh
sudo useradd --system --create-home --home-dir /var/lib/kante --shell /bin/bash kante
sudo loginctl enable-linger kante          # its services start at boot
sudo -iu kante
curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh -s -- -y --profile minimal
export XDG_RUNTIME_DIR=/run/user/$(id -u)  # needed for `systemctl --user` after `sudo -iu`
git clone https://github.com/justmycode37/Santiago-de-Claude ~/kante-host/repo
~/kante-host/repo/deploy/deploy.sh --install    # or: --install --no-tunnel
```

`deploy.sh --install` downloads `cloudflared` (not with `--no-tunnel`) and the data (about 900 MB), builds the first release and starts the
services. `kante-data` names swisstopo's terrain model the first night and builds a release with it (the build reads the
tiles the walks need, in ranges, and keeps their heights: some 400 MB); until then walks are timed as if flat. For live data, put the opentransportdata.swiss key in `~/kante-host/secrets/otd.json` as
`{"siri-et": "…"}` (mode 600) before running it, or add it later and restart `kante-engine`.

## An engine of your own, to test with

On your own Linux machine, or in WSL on Windows (Ubuntu with systemd), as your own user:

```sh
git clone https://github.com/justmycode37/Santiago-de-Claude ~/kante-host/repo
KANTE_PORT=8480 ~/kante-host/repo/deploy/deploy.sh --install --test
```

`--test` leaves out the tunnel and both timers: nothing is public, and it stays as it is until you say otherwise. The checkout and the data take a few GB, the first build some ten minutes.

```sh
~/kante-host/repo/deploy/deploy.sh --force                          # the newest main
KANTE_BRANCH=my-branch ~/kante-host/repo/deploy/deploy.sh --force   # a branch, as pushed
~/kante-host/repo/deploy/deploy.sh --refresh-data --now             # new timetable, map and travel times
```

- **Website:** add `?kante=http://127.0.0.1:8480` to the page's address, of the published site or of `npm run dev`.
- **Another device:** `tailscale serve --bg --https=8480 http://127.0.0.1:8480` gives it an address that only your own devices reach. The
  website takes that one from `config.js` (`apps/web/config.example.js`).
- **Live data** needs a key of your own (above); without one there is the timetable only.
- **WSL** stops when nothing on Windows uses it: `wsl -d Ubuntu --exec sleep infinity` keeps it running.

## What a deploy does

`deploy.sh` fetches `main`. A change to the engine (`engine/rust`), its API schema (`engine/proto/kante`) or the
station routing graphs (`data/stations3d`) triggers a build.

1. builds the engine (told its commit, which `GetMeta` then names),
2. builds the data caches with the new engine, in a new folder under `~/kante-host/releases/` (the building
   address register, the doors of most buildings, is fetched first if the host has no valid one; without one it
   warns and goes on),
3. checks that the new release keeps every feature the running engine lists (below); if not, it stops there,
4. points `~/kante-host/current` at the new folder and restarts the engine,
5. checks that the engine answers, has a timetable and can search. If not, it goes back to the release
   before.

The Rust build embeds each distinct routing model named by the station index. A missing file fails compilation.
During step 2, `kante build` also validates every embedded graph with the journey planner's reader. The server,
phones and browser use the same bundle for a given commit. At runtime they expand models on demand. No separate
station directory is needed in the release. Rebuild the binary to update the graphs.

### Features

`GetMeta` lists what the engine has (`features`), and the apps count on all of it. A release built without one of
its inputs (the maps of the countries around, a directory, Wikidata's pictures) would lack a part
without a word, so before switching `deploy.sh` loads the new release's data as the engine would (`kante features`,
for a minute or two the memory of a second engine) and compares its features with the running engine's. One that
lacks any is not switched to: the deploy fails (status 1: the commit is not tried again, `deploy.sh --refresh-data` tries
again with its next release), the log
says `ERROR: … lacks features the running engine lists: …`, and `deploy.sh --status` shows it until a release keeps them all
(`~/kante-host/state/lost-features`). Three exceptions: losing `search-pictures` alone is only a warning (the release
is switched to; the log and `deploy.sh --status` say so): the engine lists it only when every Wikidata item its map names is
cached, so a Wikidata outage, or a refusal without `KANTE_WIKIDATA_UA`, while a new map's few new items are fetched
would otherwise hold up every timetable release, and all that is missing meanwhile are some pictures; when the
running engine's timetable ends tomorrow or before, the release is switched to all the same (with the error: trips
matter more); and a feature given up on purpose is named in `KANTE_ALLOW_LOST_FEATURES` (in `config.env`, or on the
command line of a `deploy.sh --force`).

The maps of the countries around are cut with the release's own binary. Where they cannot be cut at all (no binary,
no timetable), `fetch-data.sh` fails on the host (`KANTE_REQUIRE_BORDER=1`, set by `deploy.sh` and
`deploy.sh --refresh-data`) instead of warning as it does on a development machine, and the build stops. `bash
deploy/test_deploy.sh` checks both guards, and the recovery of a deploy that was killed (below), without a host.

A commit is tried once. If its build fails, the running engine stays as it is and the next commit is
tried. A deploy that is killed instead (its unit's time limit, a reboot) leaves a marker
(`~/kante-host/state/attempt`): the next run removes the release folder it left half built and tries the commit
again, once; one killed after switching to the new release has the engine restarted and checked, and goes back to
the release before if it is not healthy. The deploy unit may run 4 hours (a first build that fetches every input),
the data unit 6. The deploy and data services run with `OOMScoreAdjust=900`, so when memory runs out the kernel kills a
build, not the engine. The two newest releases are kept; the caches of the older one are packed with xz (a third of
their size) while no engine runs from it, and unpacked when a deploy goes back to it. A deploy takes about 2 minutes on a
12-core machine, and the engine is down for a few seconds at the restart.

## The public address

`deploy.sh --tunnel` picks one of three ways:

| If this exists | Tunnel | Address |
|---|---|---|
| `~/kante-host/cloudflared.yml` | named tunnel, set up with `cloudflared tunnel login` | fixed, on your own domain |
| `~/kante-host/secrets/tunnel-token` | tunnel made in the Cloudflare dashboard or with its API | fixed, on your own domain |
| neither | quick tunnel, no Cloudflare account | `https://….trycloudflare.com`, new at every start |

A fixed address needs a domain on a Cloudflare account. For the token way, make a tunnel under Zero Trust ›
Networks › Tunnels, add a public hostname that points to `http://127.0.0.1:8080`, and save the token it
shows to `~/kante-host/secrets/tunnel-token` (mode 600). For the other way:

```sh
~/kante-host/bin/cloudflared tunnel login                 # open the link, pick the domain
~/kante-host/bin/cloudflared tunnel create kante          # prints the tunnel id
~/kante-host/bin/cloudflared tunnel route dns kante kante.example.org
cat > ~/kante-host/cloudflared.yml <<END
tunnel: <tunnel id>
credentials-file: $HOME/.cloudflared/<tunnel id>.json
ingress:
  - hostname: kante.example.org
    service: http://127.0.0.1:8080
  - service: http_status:404
END
rm ~/.cloudflared/cert.pem                                # only needed to create the tunnel
systemctl --user restart kante-tunnel
```

## Day to day

Run these as the service user, with `XDG_RUNTIME_DIR` set as above.

```sh
~/kante-host/repo/deploy/deploy.sh --status        # release, engine, live data, public address
~/kante-host/repo/deploy/deploy.sh --force         # build and switch now
xz -d ~/kante-host/releases/<older>/data/built/*.xz; ln -sfn ~/kante-host/releases/<older> ~/kante-host/current && systemctl --user restart kante-engine   # go back
```

The logs are in the system journal, so read them from an account with `sudo`:

```sh
sudo journalctl _SYSTEMD_USER_UNIT=kante-deploy.service -n 50    # what the last deploys did
sudo journalctl _SYSTEMD_USER_UNIT=kante-engine.service -f       # engine log
```

`deploy.sh` is used straight from the checkout, so it follows `main`. So do the unit files:
`deploy.sh` copies a changed one to `~/.config/systemd/user/` and reloads systemd (a new time limit also holds for a
run in progress). A running tunnel does not: after changing tunnel settings in `deploy.sh`, restart `kante-tunnel`.

To watch another branch or use another port, put `KANTE_BRANCH=…` or `KANTE_PORT=…` in
`~/kante-host/config.env`.

The downloaded data is not refreshed by itself. To refresh it, run
`KANTE_RAW=~/kante-host/raw ~/kante-host/repo/engine/scripts/fetch-data.sh --refresh`, then
`deploy.sh --force`.

## Keeping the data fresh

`deploy.sh --refresh-data` (daily, `kante-data.timer`):

- **Timetable.** The national timetable is fetched again on Mondays and Thursdays, when it is updated, and a
  new release is built from it with `deploy.sh --force`. A timetable year ends on the second Sunday of
  December (13 December 2026); `engine/scripts/fetch-data.sh` then switches to the next year's dataset by
  itself, so the engine keeps knowing trips after that day. The 02:30 run on that Sunday does the switch,
  before the first trains. In the 30 days before the change, the next year's timetable is joined to this one
  (`engine/scripts/merge-gtfs.py`), so a trip after the change can already be planned; the engine then holds
  both years' trips (about 40% more). `deploy.sh --refresh-data` compares the timetable of the *running* release with the one in
  force, so a failed download or build is tried again the next night, and a release is only kept when its
  timetable is valid today (`deploy.sh` checks `validTo`).
- **Wikidata's photos and logos** for the engine's search (`raw/wikidata/pictures.tsv`): on Mondays, for up to 30
  minutes, the items not fetched yet or a month old; every build fetches the items not fetched yet (those of places
  new in the map) for up to 10 minutes, as the engine lists `search-pictures` only when none is missing (a release
  without it is switched to all the same, with a warning: see "Features").
  Wikimedia lets a client without a contact in its User-Agent ask 10 times a minute, so the first full fetch (some
  430 requests for Switzerland) takes the deploy's run and two Mondays'; put
  `KANTE_WIKIDATA_UA="name/version (https://… or e-mail)"` in `~/kante-host/config.env` to ask 20 times faster
  ([engine/docs/SEARCH.md](../engine/docs/SEARCH.md#rebuilding)).
- **Learned travel times.** On Mondays the last 15 days of the open "Ist-Daten" archive are reduced to how
  long each hop and each stop usually takes (`engine/tools/measure/ist_daten_hops.py`, about 0.5 MB each in
  `~/kante-host/profiles`). The engine reads them within ten minutes, no restart. Days already reduced stay in
  `~/kante-host/ist-daten`, so a weekly run downloads about seven days of 0.7 GB.
- `deploy.sh` copies new or changed units from `deploy/units` and enables `kante-data.timer`, so a host set up
  before this script existed gets it with the next deploy.
- A service that runs code of the checkout names those paths in its unit (`X-Kante-Runs=`). `deploy.sh` restarts it
  when they are not what it was last started with (`~/kante-host/state/runs/`), on every run, so a checkout made by
  an older `deploy.sh` is caught up with two minutes later. A Python module it needs (`X-Kante-Python=`) that the
  host has not got is an error in every deploy's log, and exit status 3 (`deploy.sh --refresh-data` takes it as a release
  that is live).

## Live data keys

`~/kante-host/secrets/otd.json`: `{"siri-et": "…", "gtfs-rt": "…"}`. One opentransportdata.swiss key can be
subscribed to both products; without `"gtfs-rt"` the SIRI-ET key is tried for GTFS-RT too. `"formation"`: a key
subscribed to the Train Formation Service, for the coaches of a train in the 3D station view (`GetFormation`,
[docs/train-formation.md](../docs/train-formation.md)); without it the view shows only the sectors a train stops in. After a deploy,
`deploy.sh` notes in its log whether live data is coming in; `GetMeta` → `realtime.feeds` shows each feed.
