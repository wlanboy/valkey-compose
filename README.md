# Valkey-Cluster über 3 PCs

Docker-Compose-Setup für einen Valkey-Cluster (Image `valkey/valkey:9.2-trixie`, Debian) mit 3 Mastern und 3 Replicas, verteilt auf drei PCs. Auf jedem PC laufen zwei Nodes:

| PC  | Node `a` (Port 7001) | Node `b` (Port 7002)  |
|-----|----------------------|-----------------------|
| PC1 | Master 1             | Replica von Master 3  |
| PC2 | Master 2             | Replica von Master 1  |
| PC3 | Master 3             | Replica von Master 2  |

Jede Replica liegt auf einem anderen PC als ihr Master. Fällt ein PC aus, übernimmt die Replica auf einem der anderen PCs.

Zum Entwickeln und Testen gibt es zusätzlich ein [Single-PC-Setup](#single-pc-setup) mit allen sechs Nodes auf einem Rechner.

## Dateien

| Datei                    | Zweck                                                  |
|--------------------------|--------------------------------------------------------|
| `compose.yaml`           | Zwei Nodes pro PC, `network_mode: host`, Volumes       |
| `compose.single.yaml`    | Sechs Nodes auf einem PC (Single-PC-Setup)             |
| `config/valkey.conf`     | Gemeinsame Konfiguration: Cluster, RDB + AOF, ACL      |
| `.env.example`           | Vorlage für die `.env` pro PC                          |
| `users.txt.example`      | Vorlage für die initiale Benutzerliste                 |
| `gen-users-acl.sh`       | Erzeugt `users.acl` aus `.env` und `users.txt`         |
| `cluster-init.sh`        | Baut den Cluster über 3 PCs einmalig auf               |
| `cluster-init-single.sh` | Baut den Single-PC-Cluster einmalig auf                |

## Voraussetzungen

- Docker mit Compose-Plugin auf allen drei PCs, Linux (wegen `network_mode: host`)
- Die PCs erreichen sich gegenseitig auf den TCP-Ports 7001, 7002, 17001 und 17002 (Client-Port und Cluster-Bus = Port + 10000). Beispiel mit ufw:

  ```bash
  sudo ufw allow from 192.168.1.0/24 to any port 7001:7002 proto tcp
  sudo ufw allow from 192.168.1.0/24 to any port 17001:17002 proto tcp
  ```

- Memory Overcommit ist aktiviert. Ohne diese Einstellung warnt Valkey beim Start, und Hintergrund-Saves können fehlschlagen:

  ```bash
  echo 'vm.overcommit_memory = 1' | sudo tee /etc/sysctl.d/99-valkey.conf
  sudo sysctl --system
  ```

## Einrichtung

1. Repo auf alle drei PCs kopieren.

2. Auf jedem PC die `.env` anlegen und `HOST_IP` auf die IP dieses PCs setzen. Passwörter und `CLUSTER_HOSTS` sind auf allen PCs gleich.

   ```bash
   cp .env.example .env
   ```

3. Benutzerliste anlegen und `users.acl` erzeugen. Das reicht auf einem PC, danach `users.acl` auf die anderen PCs kopieren. Alternativ auf jedem PC mit derselben `users.txt` erzeugen.

   ```bash
   cp users.txt.example users.txt
   ./gen-users-acl.sh
   ```

4. Auf allen drei PCs starten:

   ```bash
   docker compose up -d
   docker compose ps    # beide Container "healthy"
   ```

5. Auf einem PC den Cluster initialisieren:

   ```bash
   ./cluster-init.sh
   ```

   Das Skript prüft zuerst, ob alle sechs Nodes erreichbar sind. Ist der Cluster schon aufgebaut, bricht es ohne Änderung ab.

## Benutzer

`gen-users-acl.sh` legt drei User fest an und ergänzt alle User aus `users.txt`:

| User       | Zweck                                                             |
|------------|-------------------------------------------------------------------|
| `default`  | deaktiviert, ohne Anmeldung geht nichts                           |
| `admin`    | alle Rechte, Passwort `VALKEY_ADMIN_PASSWORD`                     |
| `replica`  | nur Replikation, Passwort `VALKEY_REPL_PASSWORD`                  |
| aus `users.txt` | z. B. `app`, `readonly`, `monitor` aus der Vorlage           |

In `users.acl` stehen nur SHA-256-Hashes der Passwörter. Die Klartext-Passwörter liegen in `.env` und `users.txt`. Beide Dateien sind in `.gitignore` eingetragen.

Benutzer später ändern: `users.txt` anpassen, `./gen-users-acl.sh` ausführen, `users.acl` auf alle PCs verteilen und auf jedem PC neu laden:

```bash
docker exec valkey-a valkey-cli --user admin -p 7001 acl load
docker exec valkey-b valkey-cli --user admin -p 7002 acl load
```

Die Datei ist read-only eingebunden. `ACL SETUSER` wirkt deshalb nur bis zum nächsten Neustart, `ACL SAVE` schlägt fehl.

## Persistenz

Jeder Node hat ein eigenes Volume (`valkey_valkey-a-data`, `valkey_valkey-b-data`) mit:

- `nodes.conf`: Node-ID und Cluster-Zustand. Damit findet ein Node nach einem Neustart seinen Platz im Cluster wieder.
- `appendonlydir/`: AOF mit `appendfsync everysec`, maximal etwa eine Sekunde Datenverlust
- `dump.rdb`: RDB-Snapshots als zusätzliche Sicherung

`docker compose down` lässt die Volumes stehen. `docker compose down -v` löscht sie. Danach muss der Node neu in den Cluster aufgenommen werden.

## Nutzung

Clients brauchen Cluster-Unterstützung und eine Liste von mindestens einem Node:

```bash
valkey-cli -c -h 192.168.1.11 -p 7001 --user app --pass <passwort>
```

Status prüfen:

```bash
docker exec valkey-a valkey-cli --user admin -p 7001 cluster info
docker exec valkey-a valkey-cli --user admin --cluster check 192.168.1.11:7001
```

## Hinweise

- Valkey lauscht nur auf `HOST_IP` und `127.0.0.1`, nicht auf allen Interfaces.
- Ändert sich die IP eines PCs, `HOST_IP` anpassen und die Container neu starten. Valkey meldet die neue Adresse über `cluster-announce-ip` an die anderen Nodes.
- Andere Ports: `VALKEY_PORT_A` und `VALKEY_PORT_B` in der `.env` setzen, auf allen PCs gleich. Die Firewall-Regeln entsprechend anpassen.

## Single-PC-Setup

`compose.single.yaml` startet alle sechs Nodes auf einem Rechner, auf den Ports 7001 bis 7006 (Cluster-Bus 17001 bis 17006). Clients sprechen wie beim Drei-PC-Setup das Cluster-Protokoll. Damit lässt sich Anwendungscode gegen einen echten Cluster testen, inklusive Slot-Redirects und Hash-Tags.

Die Replicas fangen hier nur den Ausfall einzelner Container ab. Fällt der PC aus, ist der ganze Cluster weg. Für den Betrieb ist das Drei-PC-Setup gedacht.

Beide Setups nutzen dieselben Ports. Auf einem PC läuft deshalb immer nur eines von beiden.

Einrichtung:

1. `.env` anlegen. Gebraucht werden nur `VALKEY_ADMIN_PASSWORD`, `VALKEY_REPL_PASSWORD` und `SINGLE_HOST_IP`. Mit `127.0.0.1` (Standard) ist der Cluster nur lokal erreichbar. Mit der LAN-IP des PCs erreichen ihn auch andere Rechner. Dafür muss die Firewall die Ports 7001 bis 7006 und 17001 bis 17006 freigeben.

   ```bash
   cp .env.example .env
   ```

2. Benutzerliste anlegen und `users.acl` erzeugen, wie beim Drei-PC-Setup:

   ```bash
   cp users.txt.example users.txt
   ./gen-users-acl.sh
   ```

3. Starten und den Cluster initialisieren:

   ```bash
   docker compose -f compose.single.yaml up -d
   docker compose -f compose.single.yaml ps    # alle sechs Container "healthy"
   ./cluster-init-single.sh
   ```

   `valkey-cli --cluster create` verteilt dabei Master und Replicas selbst. Die Warnung, dass Replicas auf demselben Host wie ihr Master liegen, ist hier zu erwarten.

Nutzung und Status:

```bash
valkey-cli -c -h 127.0.0.1 -p 7001 --user app --pass <passwort>
docker exec valkey-single-1 valkey-cli --user admin --cluster check 127.0.0.1:7001
```

Die Volumes heißen `valkey-single_valkey-1-data` bis `valkey-single_valkey-6-data`. `docker compose -f compose.single.yaml down -v` löscht sie, danach muss `./cluster-init-single.sh` erneut laufen.
