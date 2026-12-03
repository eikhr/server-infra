#!/usr/bin/env bash
# Moves Transmission's web UI/RPC off the LAN (plain HTTP on :9091) to the
# host-services bridge, where Traefik serves it as https://torrent.eikhr.no
# with post-quantum-only TLS, tailnet only (traefik/dynamic/pq.yml).
#
# Run once with sudo, after `docker compose up -d` has created the bridge.
# Idempotent. The BitTorrent peer port (51413) is not touched.
set -euo pipefail

SETTINGS=/etc/transmission-daemon/settings.json
BRIDGE_IP=172.31.250.1

ip -4 addr show br-hostsvc | grep -q "inet $BRIDGE_IP/" || {
    echo "br-hostsvc with $BRIDGE_IP is missing: run 'docker compose up -d' in server-infra first" >&2
    exit 1
}

# The daemon rewrites settings.json on exit, so edit only while it is stopped.
systemctl stop transmission-daemon
cp --update=none "$SETTINGS" "$SETTINGS.pre-pq"

python3 - "$SETTINGS" "$BRIDGE_IP" <<'EOF'
import json, sys
path, bridge_ip = sys.argv[1:]
s = json.load(open(path))
s["rpc-bind-address"] = bridge_ip
# Requests arrive from Traefik's address on the bridge.
wl = [w for w in s.get("rpc-whitelist", "127.0.0.1").split(",") if w]
for entry in ("127.0.0.1", "172.31.250.*"):
    if entry not in wl:
        wl.append(entry)
s["rpc-whitelist"] = ",".join(wl)
s["rpc-whitelist-enabled"] = True
hw = [h for h in s.get("rpc-host-whitelist", "").split(",") if h]
if "torrent.eikhr.no" not in hw:
    hw.append("torrent.eikhr.no")
s["rpc-host-whitelist"] = ",".join(hw)
s["rpc-host-whitelist-enabled"] = True
json.dump(s, open(path, "w"), indent=4, sort_keys=True)
EOF

# The bind address only exists once Docker has brought the bridge up.
mkdir -p /etc/systemd/system/transmission-daemon.service.d
cat > /etc/systemd/system/transmission-daemon.service.d/after-docker.conf <<'EOF'
[Unit]
After=docker.service
Wants=docker.service
EOF
systemctl daemon-reload
systemctl start transmission-daemon

sleep 2
ss -tlnp | grep ':9091 ' || { echo "Transmission is not listening on :9091; check: journalctl -u transmission-daemon" >&2; exit 1; }
echo "OK. Undo: stop the service, restore $SETTINGS.pre-pq, remove the after-docker.conf drop-in."
