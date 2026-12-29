#!/bin/bash
# Sets the always-on server up, or brings what root owns there up to date. As root, from a folder with deploy/server's files:
#   setup.sh <the building machine's public key> <its address in the tailnet>
set -euo pipefail
cd "$(dirname "$0")"
key=$1 from=$2 image=/var/lib/kante.img
[[ $key == ssh-ed25519\ * && $from =~ ^[0-9.]+$ ]] || { echo "usage: setup.sh 'ssh-ed25519 …' 100.x.y.z" >&2 && exit 1; }
for c in nft rsync rrsync curl mkfs.ext4; do command -v "$c" >/dev/null || { echo "missing: $c" >&2 && exit 1; }; done

# `kante` runs the engine, `kante-in` takes the releases in (its home is root's: it cannot change what its key may do).
getent passwd kante >/dev/null || useradd --system --user-group --home-dir /nonexistent --no-create-home --shell /usr/sbin/nologin kante
getent passwd kante-in >/dev/null || useradd --system --user-group --home-dir /etc/kante/in --no-create-home --shell /bin/bash kante-in
install -d -m 755 /etc/kante /etc/kante/in /etc/kante/in/.ssh
echo "restrict,from=\"$from\",command=\"/usr/local/lib/kante/receive.sh\" $key" >/etc/kante/in/.ssh/authorized_keys
chmod 644 /etc/kante/in/.ssh/authorized_keys

# Room for three releases (one runs, the one before, one comes in).
if [[ ! -e $image ]]; then
  truncate -s 12G $image.part && chmod 600 $image.part && mkfs.ext4 -q -m 0 $image.part && mv $image.part $image
fi
install -m 644 kante@.service kante-back.service kante.slice var-lib-kante.mount kante-probe.service kante-watch.{service,timer} /etc/systemd/system/
install -D -m 644 trial.conf /etc/systemd/system/kante@next.service.d/trial.conf
install -D -m 755 -t /usr/local/lib/kante room.sh receive.sh check.sh watch.sh
install -m 644 net.nft /etc/kante/
install -m 644 polkit.rules /etc/polkit-1/rules.d/50-kante.rules
nft -c -f /etc/kante/net.nft
systemctl daemon-reload
systemctl enable --now var-lib-kante.mount
install -d -o kante-in -g kante-in -m 755 /var/lib/kante /var/lib/kante/{releases,occupancy,profiles}
install -d -o kante -g kante -m 750 /var/lib/kante/{shares,state}
install -d -o root -g kante -m 750 /var/lib/kante/secrets
systemctl enable kante-back.service kante@current.service
if [[ -d /etc/kante/watch ]]; then
  systemctl enable --now kante-watch.timer
else
  echo "alerts off: configure /etc/kante/watch as in deploy/README.md" >&2
fi
echo "ready: the first release can be sent"
