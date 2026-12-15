#!/usr/bin/env bash
# Baut den Cluster einmalig auf. Auf EINEM PC ausführen, wenn auf allen drei
# PCs die Container laufen (docker compose up -d).
#
# Verteilung (Replica immer auf einem anderen PC als ihr Master):
#   PC1:a Master  <-  PC2:b Replica
#   PC2:a Master  <-  PC3:b Replica
#   PC3:a Master  <-  PC1:b Replica
set -euo pipefail
cd "$(dirname "$0")"

set -a; source .env; set +a
read -ra HOSTS <<< "${CLUSTER_HOSTS:?CLUSTER_HOSTS fehlt in .env}"
[[ ${#HOSTS[@]} -eq 3 ]] || { echo "CLUSTER_HOSTS braucht genau 3 IPs" >&2; exit 1; }
PA=${VALKEY_PORT_A:-7001}
PB=${VALKEY_PORT_B:-7002}

# valkey-cli aus dem lokalen Container, Passwort kommt über VALKEYCLI_AUTH
cli() { docker compose exec -T valkey-a valkey-cli --user admin "$@"; }

echo "Prüfe Erreichbarkeit aller Nodes ..."
for h in "${HOSTS[@]}"; do
  for p in "$PA" "$PB"; do
    if [[ "$(cli -h "$h" -p "$p" ping 2>&1)" != "PONG" ]]; then
      echo "Node $h:$p nicht erreichbar (Firewall? Ports $p und $((p + 10000)))" >&2
      exit 1
    fi
  done
done

if cli -h "${HOSTS[0]}" -p "$PA" cluster info | grep -q '^cluster_state:ok'; then
  echo "Cluster ist bereits initialisiert, nichts zu tun."
  exit 0
fi

echo "Lege Master an ..."
cli --cluster create "${HOSTS[0]}:$PA" "${HOSTS[1]}:$PA" "${HOSTS[2]}:$PA" \
    --cluster-replicas 0 --cluster-yes

for i in 0 1 2; do
  master="${HOSTS[$i]}:$PA"
  replica="${HOSTS[$(( (i + 1) % 3 ))]}:$PB"
  master_id=$(cli -h "${HOSTS[$i]}" -p "$PA" cluster myid | tr -d '\r')
  echo "Hänge Replica $replica an Master $master ..."
  cli --cluster add-node "$replica" "$master" \
      --cluster-slave --cluster-master-id "$master_id"
done

echo "Warte auf Replikation ..."
sleep 5
cli --cluster check "${HOSTS[0]}:$PA"
