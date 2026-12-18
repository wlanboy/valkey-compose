#!/usr/bin/env bash
# Baut den Cluster über 3 PCs auf oder nimmt leere Nodes wieder auf. Auf EINEM PC
# ausführen, wenn auf allen drei PCs die Container laufen (docker compose up -d).
#
# Verteilung (Replica immer auf einem anderen PC als ihr Master):
#   Shard 1: PC1:a Master  <-  PC2:b Replica
#   Shard 2: PC2:a Master  <-  PC3:b Replica
#   Shard 3: PC3:a Master  <-  PC1:b Replica
#
# Das Skript darf mehrfach laufen:
# - Alle sechs Nodes leer: legt die Master an und hängt die Replicas an.
# - Einzelne Nodes leer (abgebrochener erster Lauf, docker compose down -v,
#   neue Platte): entfernt deren alte Einträge aus dem Cluster und hängt sie als
#   Replica an den anderen Node ihres Shards.
# Zum Schluss sorgt cluster-rebalance.sh dafür, dass jeder PC genau einen Master hat.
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

# Shard i besteht aus Node a auf PC i und Node b auf dem nächsten PC
a_node() { echo "${HOSTS[$1]}:$PA"; }
b_node() { echo "${HOSTS[$(( ($1 + 1) % 3 ))]}:$PB"; }

all=()
for i in 0 1 2; do all+=("$(a_node "$i")" "$(b_node "$i")"); done

echo "Prüfe Erreichbarkeit aller Nodes ..."
check_reachable "${all[@]}"

empty=()
members=()
for addr in "${all[@]}"; do
  if is_empty "$addr"; then empty+=("$addr"); else members+=("$addr"); fi
done

# Alte Einträge aus dem Cluster entfernen: Nodes mit Status fail, deren ID zu
# keinem der laufenden Nodes gehört. Ihre Adresse ist oft schon geleert
# (:0@0, noaddr), deshalb zählt nur die ID. CLUSTER FORGET muss auf jedem Node
# laufen, der den Eintrag kennt.
forget_stale() {
  local ids=() id m addr
  for addr in "${members[@]}"; do ids+=("$(myid "$addr")"); done
  for id in $(on "${members[0]}" cluster nodes | tr -d '\r' |
              awk '$3 ~ /(^|,)fail(,|$)/ { print $1 }'); do
    [[ " ${ids[*]} " == *" $id "* ]] && continue
    echo "Entferne alten Eintrag $id ..."
    for m in "${members[@]}"; do
      on "$m" cluster forget "$id" > /dev/null 2>&1 || true
    done
  done
}

if (( ${#empty[@]} == 0 )); then
  echo "Alle sechs Nodes gehören zum Cluster."
  forget_stale
  ./cluster-rebalance.sh
  exit 0
fi

if (( ${#empty[@]} == 6 )); then
  echo "Lege Master an ..."
  cli --cluster create "$(a_node 0)" "$(a_node 1)" "$(a_node 2)" \
      --cluster-replicas 0 --cluster-yes
  wait_for 30 "Cluster-Status ok" cluster_ok "$(a_node 0)"
  members=("$(a_node 0)" "$(a_node 1)" "$(a_node 2)")
  empty=("$(b_node 0)" "$(b_node 1)" "$(b_node 2)")
fi

# Zu jedem leeren Node den anderen Node seines Shards bestimmen. Sind beide leer,
# fehlen die Daten des Shards, und das Skript ändert nichts.
targets=()
partners=()
for i in 0 1 2; do
  a=$(a_node "$i")
  b=$(b_node "$i")
  for node in "$a" "$b"; do
    [[ " ${empty[*]} " == *" $node "* ]] || continue
    partner=$([[ "$node" == "$a" ]] && echo "$b" || echo "$a")
    if [[ " ${empty[*]} " == *" $partner "* ]]; then
      echo "Shard $((i + 1)): $a und $b sind beide leer, die Daten dieses Shards fehlen." >&2
      echo "Siehe README, Abschnitt \"Shard ohne Daten\"." >&2
      exit 1
    fi
    targets+=("$node")
    partners+=("$partner")
  done
done

# Nach einem Ausfall braucht der Cluster einige Sekunden für den Failover
for partner in "${partners[@]}"; do
  wait_for 60 "$partner wird Master" is_master "$partner"
done
forget_stale

for k in "${!targets[@]}"; do
  node=${targets[$k]}
  partner=${partners[$k]}
  echo "Hänge Replica $node an Master $partner ..."
  cli --cluster add-node "$node" "$partner" \
      --cluster-replica --cluster-master-id "$(myid "$partner")"
  members+=("$node")
done

echo "Warte auf Replikation ..."
for node in "${targets[@]}"; do
  wait_for 120 "Replica $node synchron" replica_up "$node"
done

./cluster-rebalance.sh
