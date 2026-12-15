#!/usr/bin/env bash
# Baut den Single-PC-Cluster einmalig auf, wenn die sechs Container aus
# compose.single.yaml laufen (docker compose -f compose.single.yaml up -d).
#
# 3 Master, 3 Replicas, alle auf SINGLE_HOST_IP (Standard 127.0.0.1),
# Ports 7001-7006. valkey-cli verteilt Master und Replicas selbst.
set -euo pipefail
cd "$(dirname "$0")"

[[ -f .env ]] || { echo ".env fehlt (Vorlage: .env.example)" >&2; exit 1; }
set -a; source .env; set +a
IP=${SINGLE_HOST_IP:-127.0.0.1}
PORTS=(7001 7002 7003 7004 7005 7006)

# valkey-cli aus dem ersten Container, Passwort kommt über VALKEYCLI_AUTH
cli() { docker compose -f compose.single.yaml exec -T valkey-1 valkey-cli --user admin "$@"; }

echo "Prüfe Erreichbarkeit aller Nodes ..."
for p in "${PORTS[@]}"; do
  if [[ "$(cli -h "$IP" -p "$p" ping 2>&1)" != "PONG" ]]; then
    echo "Node $IP:$p nicht erreichbar" >&2
    exit 1
  fi
done

if cli -h "$IP" -p "${PORTS[0]}" cluster info | grep -q '^cluster_state:ok'; then
  echo "Cluster ist bereits initialisiert, nichts zu tun."
  exit 0
fi

nodes=()
for p in "${PORTS[@]}"; do nodes+=("$IP:$p"); done

echo "Lege Cluster an ..."
cli --cluster create "${nodes[@]}" --cluster-replicas 1 --cluster-yes

echo "Warte auf Replikation ..."
sleep 5
cli --cluster check "$IP:${PORTS[0]}"
