#!/usr/bin/env bash
# Baut den Single-PC-Cluster einmalig auf, wenn die sechs Container aus
# compose.single.yaml laufen (docker compose -f compose.single.yaml up -d).
#
# 3 Master, 3 Replicas, alle auf SINGLE_HOST_IP (Standard 127.0.0.1),
# Ports 7001-7006. valkey-cli verteilt Master und Replicas selbst.
set -euo pipefail
cd "$(dirname "$0")"
source ./lib.sh
load_env
CLI_COMPOSE_FILE=compose.single.yaml
CLI_SERVICE=valkey-1

IP=${SINGLE_HOST_IP:-127.0.0.1}
nodes=()
for p in 7001 7002 7003 7004 7005 7006; do nodes+=("$IP:$p"); done

echo "Prüfe Erreichbarkeit aller Nodes ..."
check_reachable "${nodes[@]}"

empty=0
for n in "${nodes[@]}"; do is_empty "$n" && empty=$((empty + 1)); done

if (( empty == 0 )); then
  echo "Cluster ist bereits initialisiert, nichts zu tun."
  exit 0
elif (( empty < 6 )); then
  echo "Nur $empty von 6 Nodes sind leer, der Cluster ist unvollständig." >&2
  echo "Neu aufbauen: docker compose -f compose.single.yaml down -v, dann up -d und dieses Skript." >&2
  exit 1
fi

echo "Lege Cluster an ..."
cli --cluster create "${nodes[@]}" --cluster-replicas 1 --cluster-yes

echo "Warte auf Replikation ..."
for n in "${nodes[@]}"; do
  wait_for 30 "Cluster-Status ok auf $n" cluster_ok "$n"
  is_master "$n" || wait_for 60 "Replica $n synchron" replica_up "$n"
done
cli --cluster check "${nodes[0]}"
