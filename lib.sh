# Gemeinsame Funktionen für die Cluster-Skripte, wird per source eingebunden.
# Das aufrufende Skript setzt CLI_COMPOSE_FILE und CLI_SERVICE: valkey-cli läuft
# in diesem Container, das Admin-Passwort kommt dort über VALKEYCLI_AUTH.
# shellcheck shell=bash

load_env() {
  [[ -f .env ]] || { echo ".env fehlt (Vorlage: .env.example)" >&2; exit 1; }
  set -a
  # shellcheck source=/dev/null
  source .env
  set +a
}

cli() {
  docker compose -f "$CLI_COMPOSE_FILE" exec -T "$CLI_SERVICE" valkey-cli --user admin "$@"
}

# on <host:port> <befehl ...>: Befehl an einen bestimmten Node schicken
on() {
  local addr=$1; shift
  cli -h "${addr%:*}" -p "${addr##*:}" "$@"
}

# field <host:port> <feld> <befehl ...>: Wert eines Felds aus INFO oder CLUSTER INFO
field() {
  local addr=$1 name=$2; shift 2
  on "$addr" "$@" | tr -d '\r' | sed -n "s/^$name://p"
}

role()   { field "$1" role info replication; }
myid()   { on "$1" cluster myid | tr -d '\r'; }

# Node ist leer: kennt nur sich selbst und hat keine Slots
is_empty() {
  [[ "$(field "$1" cluster_known_nodes cluster info)" == 1 &&
     "$(field "$1" cluster_slots_assigned cluster info)" == 0 ]]
}

replica_up() { [[ "$(field "$1" master_link_status info replication)" == up ]]; }
is_master()  { [[ "$(role "$1")" == master ]]; }
cluster_ok() { [[ "$(field "$1" cluster_state cluster info)" == ok ]]; }

# check_reachable <host:port> ...: bricht ab, wenn ein Node nicht antwortet
check_reachable() {
  local addr
  for addr in "$@"; do
    if [[ "$(on "$addr" ping 2>&1)" != PONG ]]; then
      echo "Node $addr nicht erreichbar (Firewall? Ports ${addr##*:} und $(( ${addr##*:} + 10000 )))" >&2
      exit 1
    fi
  done
}

# wait_for <sekunden> <beschreibung> <befehl ...>: wartet, bis der Befehl Erfolg meldet
wait_for() {
  local timeout=$1 what=$2 t
  shift 2
  for (( t = 0; t < timeout; t++ )); do
    "$@" && return 0
    sleep 1
  done
  echo "Zeitüberschreitung nach ${timeout}s: $what" >&2
  return 1
}
