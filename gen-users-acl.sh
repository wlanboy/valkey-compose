#!/usr/bin/env bash
# Erzeugt aus .env und users.txt zwei Dateien, die auf allen PCs identisch sein müssen:
# - users.acl: User admin, replica und alle User aus users.txt. Passwörter stehen
#   nur als SHA-256-Hash darin.
# - masterauth.conf: Passwort, mit dem sich Replicas am Master anmelden. Valkey
#   bindet die Datei per include ein, damit das Passwort nicht im Container-Kommando
#   steht.
set -euo pipefail
cd "$(dirname "$0")"

[[ -f .env ]] || { echo ".env fehlt (Vorlage: .env.example)" >&2; exit 1; }
set -a
# shellcheck source=/dev/null
source .env
set +a
: "${VALKEY_ADMIN_PASSWORD:?fehlt in .env}"
: "${VALKEY_REPL_PASSWORD:?fehlt in .env}"

hash() { printf '%s' "$1" | sha256sum | cut -d' ' -f1; }

acl_tmp=users.acl.tmp
auth_tmp=masterauth.conf.tmp
trap 'rm -f "$acl_tmp" "$auth_tmp"' EXIT

{
  echo "user default off"
  echo "user admin on #$(hash "$VALKEY_ADMIN_PASSWORD") ~* &* +@all"
  echo "user replica on #$(hash "$VALKEY_REPL_PASSWORD") -@all +psync +replconf +ping"

  if [[ -f users.txt ]]; then
    lineno=0
    # "|| [[ -n $line ]]" liest auch eine letzte Zeile ohne Zeilenumbruch
    while IFS= read -r line || [[ -n "$line" ]]; do
      lineno=$((lineno + 1))
      line=${line%$'\r'}
      read -r name pass rules <<< "$line"
      [[ -z "${name:-}" || "$name" == \#* ]] && continue
      if [[ ! "$name" =~ ^[A-Za-z0-9_.-]+$ ]]; then
        echo "users.txt Zeile $lineno: ungültiger Name '$name' (erlaubt: A-Z a-z 0-9 _ . -)" >&2
        exit 1
      fi
      case "$name" in default|admin|replica)
        echo "users.txt Zeile $lineno: User '$name' ist reserviert" >&2; exit 1;;
      esac
      [[ -n "$pass" && -n "$rules" ]] || {
        echo "users.txt Zeile $lineno: Passwort oder Regeln für '$name' fehlen" >&2; exit 1; }
      echo "user $name on #$(hash "$pass") $rules"
    done < users.txt
  fi
} > "$acl_tmp"

# In Anführungszeichen dürfen nur \ und " nicht roh vorkommen
pw=${VALKEY_REPL_PASSWORD//\\/\\\\}
pw=${pw//\"/\\\"}
printf 'masterauth "%s"\n' "$pw" > "$auth_tmp"

# Der Container-User valkey (uid 999) muss beide Dateien lesen können
chmod 644 "$acl_tmp" "$auth_tmp"
mv "$acl_tmp" users.acl
mv "$auth_tmp" masterauth.conf
echo "users.acl ($(wc -l < users.acl) User) und masterauth.conf geschrieben"
