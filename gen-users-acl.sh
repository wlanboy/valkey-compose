#!/usr/bin/env bash
# Erzeugt users.acl aus .env (admin, replica) und users.txt (weitere User).
# Passwörter landen nur als SHA-256-Hash in users.acl.
# users.acl muss auf allen PCs identisch sein.
set -euo pipefail
cd "$(dirname "$0")"

[[ -f .env ]] || { echo ".env fehlt (Vorlage: .env.example)" >&2; exit 1; }
set -a; source .env; set +a
: "${VALKEY_ADMIN_PASSWORD:?fehlt in .env}"
: "${VALKEY_REPL_PASSWORD:?fehlt in .env}"

hash() { printf '%s' "$1" | sha256sum | cut -d' ' -f1; }

out=users.acl.tmp
{
  echo "user default off"
  echo "user admin on #$(hash "$VALKEY_ADMIN_PASSWORD") ~* &* +@all"
  echo "user replica on #$(hash "$VALKEY_REPL_PASSWORD") -@all +psync +replconf +ping"

  if [[ -f users.txt ]]; then
    while read -r name pass rules; do
      [[ -z "$name" || "$name" == \#* ]] && continue
      case "$name" in default|admin|replica)
        echo "User '$name' in users.txt ist reserviert" >&2; exit 1;;
      esac
      [[ -n "$pass" && -n "$rules" ]] || { echo "Zeile für '$name' unvollständig" >&2; exit 1; }
      echo "user $name on #$(hash "$pass") $rules"
    done < users.txt
  fi
} > "$out"

# Container-User valkey (uid 999) muss die Datei lesen können
chmod 644 "$out"
mv "$out" users.acl
echo "users.acl geschrieben ($(wc -l < users.acl) User)"
