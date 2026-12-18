#!/usr/bin/env bash
# Stellt die Soll-Verteilung wieder her: Node a auf jedem PC ist Master, Node b
# ist Replica. Nach einem PC-Ausfall übernimmt die Replica auf einem anderen PC.
# Kommt der PC zurück, ist sein Node a nur noch Replica, und ein anderer PC trägt
# zwei Master. Fällt dieser PC dann aus, fehlt dem Cluster die Mehrheit für den
# Failover. Dieses Skript schaltet in dem Fall per CLUSTER FAILOVER zurück.
#
# Auf einem PC ausführen, wenn alle sechs Nodes laufen. cluster-init.sh ruft es
# am Ende selbst auf.
set -euo pipefail
cd "$(dirname "$0")"
source ./lib.sh
load_env
CLI_COMPOSE_FILE=compose.yaml
CLI_SERVICE=valkey-a

read -ra HOSTS <<< "${CLUSTER_HOSTS:?CLUSTER_HOSTS fehlt in .env}"
[[ ${#HOSTS[@]} -eq 3 ]] || { echo "CLUSTER_HOSTS braucht genau 3 IPs" >&2; exit 1; }
PA=${VALKEY_PORT_A:-7001}
PB=${VALKEY_PORT_B:-7002}

all=()
for h in "${HOSTS[@]}"; do all+=("$h:$PA" "$h:$PB"); done
check_reachable "${all[@]}"

changed=0
for h in "${HOSTS[@]}"; do
  a="$h:$PA"
  is_master "$a" && continue
  wait_for 120 "Replica $a synchron" replica_up "$a"
  echo "Schalte $a per Failover zum Master ..."
  on "$a" cluster failover > /dev/null
  wait_for 30 "$a wird Master" is_master "$a"
  changed=1
done

for h in "${HOSTS[@]}"; do
  b="$h:$PB"
  if is_master "$b"; then
    echo "$b ist noch Master. Hat er keine Replica, fehlt ein Node im Cluster (./cluster-init.sh)." >&2
    exit 1
  fi
done

(( changed )) && echo "Verteilung wiederhergestellt." || echo "Verteilung stimmt, jeder PC hat einen Master."

echo "Warte auf Replikation ..."
for h in "${HOSTS[@]}"; do
  wait_for 120 "Replica $h:$PB synchron" replica_up "$h:$PB"
done
cli --cluster check "${HOSTS[0]}:$PA"
