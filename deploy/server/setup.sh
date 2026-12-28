#!/bin/bash
# Sets the always-on server up, or brings what root owns there up to date. As root, from a folder with deploy/server's files:
#   setup.sh <the building machine's public key> <its address in the tailnet>
set -euo pipefail
cd "$(dirname "$0")"
key=$1 from=$2
[[ $key == ssh-ed25519\ * && $from =~ ^[0-9.]+$ ]] || { echo "usage: setup.sh 'ssh-ed25519 …' 100.x.y.z" >&2 && exit 1; }
for c in nft rsync rrsync curl; do command -v "$c" >/dev/null || { echo "missing: $c" >&2 && exit 1; }; done

getent passwd kante >/dev/null ||
  useradd --system --user-group --home-dir /var/lib/kante --no-create-home --shell /bin/bash kante
install -d -o kante -g kante -m 750 /var/lib/kante /var/lib/kante/{releases,occupancy,profiles,shares,state}
# (root's own, so that nothing that runs as `kante` can change them)
install -d -o root -g kante -m 750 /var/lib/kante/{secrets,.ssh}
echo "restrict,from=\"$from\",command=\"/usr/local/lib/kante/receive.sh\" $key" >/var/lib/kante/.ssh/authorized_keys
chown root:kante /var/lib/kante/.ssh/authorized_keys && chmod 640 /var/lib/kante/.ssh/authorized_keys

install -D -m 755 -t /usr/local/lib/kante receive.sh check.sh
install -D -m 644 -t /etc/kante net.nft
install -m 644 kante@.service kante.slice /etc/systemd/system/
install -D -m 644 trial.conf /etc/systemd/system/kante@next.service.d/trial.conf
install -m 644 polkit.rules /etc/polkit-1/rules.d/50-kante.rules
systemd-analyze verify kante@current.service kante@next.service
nft -c -f /etc/kante/net.nft
systemctl daemon-reload
systemctl enable kante@current.service
echo "ready: the first release can be sent"
