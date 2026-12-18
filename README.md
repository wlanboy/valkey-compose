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

| Datei                    | Zweck                                                              |
|--------------------------|--------------------------------------------------------------------|
| `compose.yaml`           | Zwei Nodes pro PC, `network_mode: host`, Volumes                   |
| `compose.single.yaml`    | Sechs Nodes auf einem PC (Single-PC-Setup)                         |
| `config/valkey.conf`     | Gemeinsame Konfiguration: Cluster, RDB + AOF, ACL, Speicher        |
| `.env.example`           | Vorlage für die `.env` pro PC                                      |
| `users.txt.example`      | Vorlage für die initiale Benutzerliste                             |
| `gen-users-acl.sh`       | Erzeugt `users.acl` und `masterauth.conf` aus `.env` und `users.txt` |
| `cluster-init.sh`        | Baut den Cluster über 3 PCs auf und nimmt leere Nodes wieder auf   |
| `cluster-rebalance.sh`   | Macht nach einem Ausfall wieder Node `a` auf jedem PC zum Master   |
| `cluster-init-single.sh` | Baut den Single-PC-Cluster einmalig auf                            |
| `lib.sh`                 | Gemeinsame Funktionen der Cluster-Skripte                          |

## Voraussetzungen

- Docker mit Compose-Plugin auf allen drei PCs, Linux (wegen `network_mode: host`)
- Clients erreichen die Client-Ports 7001 und 7002. Die Cluster-Bus-Ports 17001 und 17002 (Port + 10000) dürfen nur die drei PCs untereinander erreichen. Der Cluster-Bus hat keine Anmeldung. Wer ihn erreicht, kann sich als Node ausgeben und die Slot-Verteilung ändern, unabhängig von den ACL-Usern. Beispiel mit ufw auf PC1, auf PC2 und PC3 entsprechend mit den IPs der jeweils anderen PCs:

  ```bash
  sudo ufw allow from 192.168.1.0/24 to any port 7001:7002 proto tcp
  sudo ufw allow from 192.168.1.12 to any port 17001:17002 proto tcp
  sudo ufw allow from 192.168.1.13 to any port 17001:17002 proto tcp
  ```

- Memory Overcommit ist aktiviert. Ohne diese Einstellung warnt Valkey beim Start, und Hintergrund-Saves können fehlschlagen:

  ```bash
  echo 'vm.overcommit_memory = 1' | sudo tee /etc/sysctl.d/99-valkey.conf
  sudo sysctl --system
  ```

## Einrichtung

1. Repo auf alle drei PCs kopieren.

2. Auf jedem PC die `.env` anlegen und `HOST_IP` auf die IP dieses PCs setzen. Passwörter, `VALKEY_MAXMEMORY` und `CLUSTER_HOSTS` sind auf allen PCs gleich.

   ```bash
   cp .env.example .env
   ```

3. Benutzerliste anlegen und `users.acl` und `masterauth.conf` erzeugen. Das reicht auf einem PC, danach beide Dateien auf die anderen PCs kopieren. Alternativ auf jedem PC mit derselben `.env` und `users.txt` erzeugen.

   ```bash
   cp users.txt.example users.txt
   ./gen-users-acl.sh
   ```

4. Auf allen drei PCs starten:

   ```bash
   docker compose up -d
   docker compose ps    # beide Container "healthy"
   ```

   Fehlt `users.acl` oder `masterauth.conf`, bricht `docker compose up` mit einer Fehlermeldung ab.

5. Auf einem PC den Cluster initialisieren:

   ```bash
   ./cluster-init.sh
   ```

   Das Skript prüft zuerst, ob alle sechs Nodes erreichbar sind. Danach legt es die Master an, hängt die Replicas an und wartet, bis alle Replicas synchron sind. Ist der Cluster schon vollständig, ändert es nichts. Bricht ein Lauf ab, setzt ein zweiter Lauf an der Stelle fort.

## Benutzer

`gen-users-acl.sh` legt drei User fest an und ergänzt alle User aus `users.txt`:

| User       | Zweck                                                             |
|------------|-------------------------------------------------------------------|
| `default`  | deaktiviert, ohne Anmeldung geht nichts                           |
| `admin`    | alle Rechte, Passwort `VALKEY_ADMIN_PASSWORD`                     |
| `replica`  | nur Replikation, Passwort `VALKEY_REPL_PASSWORD`                  |
| aus `users.txt` | z. B. `app`, `readonly`, `monitor` aus der Vorlage           |

In `users.acl` stehen nur SHA-256-Hashes der Passwörter. Das Replikations-Passwort steht zusätzlich im Klartext in `masterauth.conf`, weil sich die Replicas damit am Master anmelden. `valkey.conf` bindet die Datei per `include` ein. Klartext-Passwörter liegen also in `.env`, `users.txt` und `masterauth.conf`. Alle drei Dateien stehen in `.gitignore`.

Benutzernamen dürfen nur aus Buchstaben, Ziffern, `_`, `.` und `-` bestehen. Das Skript bricht bei einer fehlerhaften Zeile mit der Zeilennummer ab und lässt die bestehende `users.acl` unverändert.

Benutzer später ändern: `users.txt` anpassen, `./gen-users-acl.sh` ausführen, `users.acl` auf alle PCs verteilen und auf jedem PC neu laden:

```bash
docker exec valkey-a valkey-cli --user admin -p 7001 acl load
docker exec valkey-b valkey-cli --user admin -p 7002 acl load
```

Die Datei ist read-only eingebunden. `ACL SETUSER` wirkt deshalb nur bis zum nächsten Neustart, `ACL SAVE` schlägt fehl.

Ändert sich `VALKEY_REPL_PASSWORD`, muss nach dem Verteilen von `users.acl` und `masterauth.conf` jeder Node neu starten, weil Valkey `masterauth.conf` nur beim Start liest. Dafür auf jedem PC nacheinander `docker compose restart` ausführen und danach `./cluster-rebalance.sh`.

## Speicher

`VALKEY_MAXMEMORY` in der `.env` begrenzt den Speicher pro Node (Standard `1gb`). Ist die Grenze erreicht, lehnt Valkey Schreibbefehle mit einem Fehler ab (`maxmemory-policy noeviction`). Für einen Cache, bei dem Valkey alte Keys löschen darf, `maxmemory-policy` in `config/valkey.conf` auf `allkeys-lru` setzen.

Bei RDB-Snapshots und AOF-Rewrites startet Valkey einen Kindprozess. Solange er läuft, kann der Speicherbedarf eines Nodes bis auf das Doppelte steigen. Ein PC mit zwei Nodes braucht also mindestens 4 × `VALKEY_MAXMEMORY` freien RAM.

## Persistenz

Jeder Node hat ein eigenes Volume (`valkey_valkey-a-data`, `valkey_valkey-b-data`) mit:

- `nodes.conf`: Node-ID und Cluster-Zustand. Damit findet ein Node nach einem Neustart seinen Platz im Cluster wieder.
- `appendonlydir/`: AOF mit `appendfsync everysec`, maximal etwa eine Sekunde Datenverlust
- `dump.rdb`: RDB-Snapshots als zusätzliche Sicherung

`docker compose down` lässt die Volumes stehen. `docker compose down -v` löscht sie. Danach nimmt `./cluster-init.sh` die leeren Nodes wieder auf (siehe [Leere Nodes wieder aufnehmen](#leere-nodes-wieder-aufnehmen)).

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

## Ausfall eines PCs

Fällt ein PC aus, merken die anderen Nodes das nach `cluster-node-timeout` (5 Sekunden). Die Replica seines Masters auf dem nächsten PC wird zum Master. Bis dahin schlagen Zugriffe auf diesen Shard fehl.

Kommt der PC zurück, meldet sich sein Node `a` nur noch als Replica an. Ein anderer PC trägt dann zwei Master. Fällt dieser PC als nächstes aus, sind zwei von drei Mastern weg. Den verbliebenen Nodes fehlt dann die Mehrheit für einen Failover, und der Cluster bleibt ausgefallen, obwohl ein PC noch läuft.

Deshalb nach jedem Ausfall, sobald alle drei PCs wieder laufen, auf einem PC ausführen:

```bash
./cluster-rebalance.sh
```

Das Skript wartet, bis jeder Node `a` synchron ist, schaltet ihn per `CLUSTER FAILOVER` zum Master und prüft danach, dass alle Nodes `b` Replicas sind. Ein manueller Failover verliert keine Daten, weil der alte Master erst umschaltet, wenn die Replica alle Schreibvorgänge hat.

## Leere Nodes wieder aufnehmen

Nach `docker compose down -v`, einer neuen Platte oder einem neu installierten PC starten die Nodes ohne Daten und ohne `nodes.conf`. Der Cluster führt sie dann noch unter ihrer alten Node-ID als ausgefallen.

Auf diesem PC `docker compose up -d` ausführen und dann auf einem beliebigen PC:

```bash
./cluster-init.sh
```

Das Skript erkennt leere Nodes daran, dass sie nur sich selbst kennen und keine Slots haben. Es entfernt die alten Einträge mit Status `fail` per `CLUSTER FORGET` von allen anderen Nodes und hängt jeden leeren Node als Replica an den anderen Node seines Shards. Alte Einträge räumt das Skript auch dann auf, wenn kein Node leer ist. Zum Schluss ruft es `cluster-rebalance.sh` auf, das die Nodes `a` wieder zu Mastern macht.

### Shard ohne Daten

Sind beide Nodes eines Shards leer, etwa PC1 `a` und PC2 `b` gleichzeitig, sind die Daten dieses Shards weg. Der Cluster steht dann mit `cluster_state:fail`, weil `cluster-require-full-coverage yes` gesetzt ist. `cluster-init.sh` bricht in diesem Fall ab.

Gibt es ein Backup, die Volumes der beiden Nodes daraus zurückspielen (siehe [Backup](#backup)). Die Nodes kommen dann mit ihrer alten Node-ID zurück, und der Cluster nimmt sie ohne weitere Schritte auf. Danach `./cluster-rebalance.sh` ausführen.

Ohne Backup bekommt der leere Node `a` die verwaisten Slots, aber ohne Daten. `valkey-cli --cluster add-node` lehnt neue Nodes ab, solange Slots unbelegt sind. Der Node kommt deshalb per `CLUSTER MEET` in den Cluster. Beispiel für Shard 1 (PC1 `a` und PC2 `b` leer):

```bash
# Alte Einträge mit Status fail anzeigen. Die Zeile des alten Masters nennt
# seine Slots, hier 0-5460.
docker exec valkey-a valkey-cli --user admin -h 192.168.1.12 -p 7001 cluster nodes | grep fail

# Jede alte ID auf jedem verbliebenen Node vergessen:
# 192.168.1.12:7001, 192.168.1.13:7001, 192.168.1.11:7002, 192.168.1.13:7002
docker exec valkey-a valkey-cli --user admin -h 192.168.1.12 -p 7001 cluster forget <alte-id>

# PC1:7001 aufnehmen und ihm die verwaisten Slots zuweisen
docker exec valkey-a valkey-cli --user admin -h 192.168.1.12 -p 7001 cluster meet 192.168.1.11 7001
docker exec valkey-a valkey-cli --user admin -h 192.168.1.11 -p 7001 cluster addslotsrange 0 5460

# Replica PC2:7002 anhängen
./cluster-init.sh
```

Nach `CLUSTER ADDSLOTSRANGE` meldet der Cluster wieder `cluster_state:ok`.

## Backup

Die Replicas schützen vor dem Ausfall eines PCs, nicht vor gelöschten oder überschriebenen Daten. Dafür braucht es Backups der Volumes. Ein Backup enthält `nodes.conf`, AOF und RDB eines Nodes. Es reicht, auf jedem PC den Node `a` zu sichern, denn er hält im Normalbetrieb die Daten seines Shards:

```bash
mkdir -p backup
docker run --rm -v valkey_valkey-a-data:/data:ro -v "$PWD/backup":/backup \
  valkey/valkey:9.2-trixie tar czf "/backup/valkey-a-$(date +%F).tar.gz" -C /data .
```

Das Backup läuft gegen den laufenden Node. Ist der letzte AOF-Eintrag dabei nur halb geschrieben, verwirft Valkey ihn beim Laden (`aof-load-truncated yes`, Standard).

Zurückspielen geht nur für einen ganzen Shard. Würde nur Node `a` gestoppt, übernähme nach 5 Sekunden seine Replica, und Node `a` holte sich beim Start deren aktuellen Datenstand. Deshalb muss die Replica zuerst gestoppt werden. Vorher mit `./cluster-rebalance.sh` sicherstellen, dass Node `a` Master ist. Beispiel für Shard 1 (PC1 `a`, Replica PC2 `b`):

```bash
# PC2: Replica stoppen, damit kein Failover passiert
docker compose stop valkey-b

# PC1: Node a stoppen, Volume aus dem Backup füllen, starten
docker compose stop valkey-a
docker run --rm -v valkey_valkey-a-data:/data -v "$PWD/backup":/backup \
  valkey/valkey:9.2-trixie sh -c 'rm -rf /data/* && tar xzf /backup/valkey-a-<datum>.tar.gz -C /data'
docker compose start valkey-a

# PC2: Replica starten, sie übernimmt den Datenstand von PC1 a
docker compose start valkey-b
```

Solange beide Nodes gestoppt sind, fehlen dem Cluster die Slots des Shards, und er lehnt alle Anfragen ab. Um den ganzen Cluster auf einen älteren Stand zurückzusetzen, zuerst alle drei Nodes `b` stoppen, dann alle drei Nodes `a`, alle Nodes `a` aus Backups vom selben Zeitpunkt füllen, die Nodes `a` starten und danach die Nodes `b`.

## Update auf ein neues Valkey-Image

Ein Update läuft PC für PC, ohne dass der Cluster ausfällt:

1. Image-Tag in `compose.yaml` ändern, auf alle PCs verteilen und dort `docker compose pull` ausführen.

2. Zuerst die Replicas: auf jedem PC nacheinander

   ```bash
   docker compose up -d valkey-b
   docker exec valkey-b valkey-cli --user admin -p 7002 info replication | grep master_link_status
   ```

   ausführen und mit dem nächsten PC warten, bis `master_link_status:up` erscheint.

3. Dann die Master. Für jeden PC zuerst auf dem nächsten PC (PC1 → PC2, PC2 → PC3, PC3 → PC1) die Replica per Failover zum Master machen:

   ```bash
   docker exec valkey-b valkey-cli --user admin -p 7002 cluster failover
   ```

   Danach auf dem PC selbst Node `a` mit dem neuen Image starten und warten, bis er `healthy` ist:

   ```bash
   docker compose up -d valkey-a
   docker compose ps
   ```

4. Auf einem PC `./cluster-rebalance.sh` ausführen. Das Skript macht die Nodes `a` wieder zu Mastern.

Den Tag in den Backup-Befehlen und in `compose.single.yaml` ebenfalls anpassen.

## Hinweise

- Valkey lauscht nur auf `HOST_IP` und `127.0.0.1`, nicht auf allen Interfaces.
- Ändert sich die IP eines PCs, `HOST_IP` anpassen und die Container neu starten. Valkey meldet die neue Adresse über `cluster-announce-ip` an die anderen Nodes.
- Andere Ports: `VALKEY_PORT_A` und `VALKEY_PORT_B` in der `.env` setzen, auf allen PCs gleich. Die Firewall-Regeln entsprechend anpassen.
- Die Passwörter stehen nicht im Container-Kommando. `VALKEY_ADMIN_PASSWORD` steht aber als `VALKEYCLI_AUTH` in der Container-Umgebung, damit Healthcheck und Skripte `valkey-cli` nutzen können. Mit `docker inspect` ist es dort lesbar.

## Single-PC-Setup

`compose.single.yaml` startet alle sechs Nodes auf einem Rechner, auf den Ports 7001 bis 7006 (Cluster-Bus 17001 bis 17006). Clients sprechen wie beim Drei-PC-Setup das Cluster-Protokoll. Damit lässt sich Anwendungscode gegen einen echten Cluster testen, inklusive Slot-Redirects und Hash-Tags.

Die Replicas fangen hier nur den Ausfall einzelner Container ab. Fällt der PC aus, ist der ganze Cluster weg. Für den Betrieb ist das Drei-PC-Setup gedacht.

Beide Setups nutzen dieselben Ports. Auf einem PC läuft deshalb immer nur eines von beiden.

Einrichtung:

1. `.env` anlegen. Gebraucht werden nur `VALKEY_ADMIN_PASSWORD`, `VALKEY_REPL_PASSWORD`, `SINGLE_HOST_IP` und `SINGLE_MAXMEMORY` (Standard `256mb` pro Node).

   Mit `SINGLE_HOST_IP=127.0.0.1` (Standard) ist der Cluster nur lokal erreichbar. Mit der LAN-IP des PCs erreichen ihn auch andere Rechner. Die Nodes lauschen dann nur auf dieser IP, nicht mehr auf `127.0.0.1`. In den Befehlen unten muss dann die LAN-IP statt `127.0.0.1` stehen. Die Firewall muss die Ports 7001 bis 7006 und 17001 bis 17006 freigeben.

   ```bash
   cp .env.example .env
   ```

2. Benutzerliste anlegen und `users.acl` und `masterauth.conf` erzeugen, wie beim Drei-PC-Setup:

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
