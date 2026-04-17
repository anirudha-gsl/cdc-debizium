# Debezium + Redis when MySQL is on a **separate server**

Use this when MySQL does **not** run on the same machine as Docker (staging DB, RDS, Azure, VM, another host on the LAN).

## Quick steps (do in order)

1. **Deploy on the CDC server**  
   Copy or clone **`cdc-redis-demo`** onto the machine that will run Docker. That host must reach **MySQL** (port `3306` or your port) and **Redis** (see §5 if Redis is remote). Install **Docker** and **Docker Compose v2**.

2. **Create the Debezium MySQL user** (DBA / Workbench / `mysql` CLI — not from the app):

   ```sql
   CREATE USER 'debezium_cdc'@'%' IDENTIFIED BY 'STRONG_PASSWORD_HERE';
   GRANT SELECT, RELOAD, SHOW DATABASES, REPLICATION SLAVE, REPLICATION CLIENT
     ON *.* TO 'debezium_cdc'@'%';
   FLUSH PRIVILEGES;
   ```

   Open **firewall / security group** from this server’s **outbound IP** to MySQL. For **Azure**, see §1.1 (firewall + TLS + binlog).

3. **Create `application.properties`** from the template:

   ```bash
   cd cdc-redis-demo
   cp debezium/config/application-external.example.properties debezium/config/application.properties
   ```

4. **Edit `debezium/config/application.properties`**

   **Redis** — If you use the **Redis container** in `docker-compose.external.yml`, keep all three addresses as **`redis:6379`** (sink, offset storage, schema history). If Redis is on **another host**, set the **same** `host:port` (and password/ACL if any) in **all three** places — see §5.1.

   **MySQL (source)** — set at least:

   | Property | Purpose |
   |----------|---------|
   | `debezium.source.database.hostname` | MySQL host or DNS (e.g. Azure: `*.mysql.database.azure.com`). Use **`host.docker.internal`** only if MySQL runs on the **same machine** as Docker. |
   | `debezium.source.database.port` | Usually `3306` |
   | `debezium.source.database.user` / `password` | The **`debezium_cdc`** user from step 2 |
   | `debezium.source.database.server.id` | Integer **unique** on that MySQL server |
   | `debezium.source.topic.prefix` | Stable name for this connector (part of Redis stream names) |
   | `debezium.source.database.include.list` | Comma-separated **database** names (tenants), e.g. `staging_db` or `staging_db,tenant_db_123` |
   | `debezium.source.table.include.list` | Comma-separated **`database.table`** entries to capture |

   **Azure TLS (if required):** add `debezium.source.database.ssl.mode=required` (see §1.1).

5. **Start Docker**

   ```bash
   docker compose -f docker-compose.external.yml up -d
   docker compose -f docker-compose.external.yml logs -f debezium
   ```

   Health check: `curl -s http://localhost:18080/q/health` (see §8; change port if you set `DEBEZIUM_HTTP_PORT`).

6. **Generate changes** — Insert/update rows in tables listed in **`table.include.list`**. Stream names are **`<topic.prefix>.<database>.<table>`** (see §6).

7. **New tenant (new database) or new table** — Debezium only captures what you list.  
   - New **database**: add it to **`database.include.list`**.  
   - New **table**: add **`dbname.table`** to **`table.include.list`**.  
   Then **restart** Debezium and watch logs:

   ```bash
   docker compose -f docker-compose.external.yml restart debezium
   docker compose -f docker-compose.external.yml logs -f debezium
   ```

   For a full connector recreate (e.g. after bigger changes), see §7.

8. **Verify Redis streams**

   Default Redis on host is mapped to **`16379`** unless you changed `REDIS_HOST_PORT`:

   ```bash
   redis-cli -p 16379 KEYS '*<your_topic_prefix>*'
   ```

   Or use the repo scripts:

   ```bash
   chmod +x scripts/list-streams.sh scripts/print-stream-sample.sh
   ./scripts/list-streams.sh
   ./scripts/print-stream-sample.sh '<topic.prefix>.<database>.<table>' 10
   ```

   Example stream key: `bt_staging.staging_db.orders` if `topic.prefix=bt_staging`, database `staging_db`, table `orders`.

---

Further detail: network (§1), Azure notes (§1.1), DBA binlog (§2), compose layout (§3), full property example (§4), Redis options (§5), naming (§6), restart (§7), health (§8), checklist (§9).

## 1. Network

- **MySQL** must accept TCP connections from the host where **Debezium** runs (security group / firewall: allow **`3306`** or your MySQL port from that IP).
- From the **Debezium host**, test:

  ```bash
  mysql -h <mysql-host-or-ip> -P 3306 -udebezium_cdc -p -e "SELECT 1"
  ```

- If that fails, fix **firewall**, **bind-address** on MySQL (`0.0.0.0` or the right interface), and **user host** (`'debezium_cdc'@'%'` or a subnet that includes the Debezium host).

### 1.1 Azure Database for MySQL (e.g. `*.mysql.database.azure.com`)

If your app uses env vars like:

| App env | Maps to Debezium |
|---------|------------------|
| `BT_DB_HOST` | `debezium.source.database.hostname` |
| `BT_DB_PORT` | `debezium.source.database.port` |
| `BT_DB_DATABASE` | One name in `debezium.source.database.include.list` (comma-separate if several tenant DBs on the same server) |

**Do not paste real passwords into git.** Prefer env injection (see Debezium Server env var mapping) or a secrets store.

**Azure firewall:** In the Azure portal, add the **outbound public IP** of the host running Debezium (or the NAT IP of your corporate egress) to **Connection security → Firewall rules**. Until this is allowed, the connector will time out or refuse connections.

**TLS:** Azure MySQL typically **requires TLS**. In `application.properties` (see [Debezium MySQL SSL](https://debezium.io/documentation/reference/stable/connectors/mysql.html#mysql-ssl-support)):

```properties
debezium.source.database.ssl.mode=required
```

Use `verify_ca` or `verify_identity` if your security team requires full certificate verification (you may need truststore settings).

**User for CDC:** `BT_DB_USERNAME` / `BT_DB_PASSWORD` are usually the **application** user. Debezium still needs **`REPLICATION SLAVE`** / **`REPLICATION CLIENT`** (and related grants). Either:

- ask the DBA to **`GRANT`** those on `primary_db_user` (if policy allows), or  
- use a **dedicated** user (e.g. `debezium_cdc`) created in Azure with the same replication grants as in §2.

If you use the app user without replication rights, the connector will fail after connecting.

**Binlog:** Confirm your **Azure MySQL SKU / configuration** supports **binary logging** for change capture (requirements differ between Single Server, Flexible Server, etc.). If binlog is off or restricted, Debezium cannot stream.

## 2. MySQL server (DBA)

- **Binary log** on, **`binlog_format=ROW`**, **`binlog_row_image=FULL`** (typical for CDC).
- **One** replication user (example):

  ```sql
  CREATE USER 'debezium_cdc'@'%' IDENTIFIED BY 'STRONG_PASSWORD_HERE';
  GRANT SELECT, RELOAD, SHOW DATABASES, REPLICATION SLAVE, REPLICATION CLIENT
    ON *.* TO 'debezium_cdc'@'%';
  FLUSH PRIVILEGES;
  ```

- **`database.server.id`** in Debezium must be **unique on that MySQL instance** (integer not used by replication).

## 3. Where Debezium runs

Same pattern as this repo: **Docker Compose** with **Redis + Debezium** only — use `docker-compose.external.yml` (no bundled MySQL).

On the **machine that will run Debezium** (your “CDC server”):

```bash
cd cdc-redis-demo
cp debezium/config/application-external.example.properties debezium/config/application.properties
# Edit application.properties — see section 4
docker compose -f docker-compose.external.yml up -d
docker compose -f docker-compose.external.yml logs -f debezium
```

**Remove or ignore** `extra_hosts: host.docker.internal` if MySQL is not on the Docker host — either:

- leave it (usually harmless), or  
- delete the `extra_hosts` block from `docker-compose.external.yml` for a cleaner prod compose.

## 4. `application.properties` example (remote MySQL)

Set the **real** hostname or IP of the MySQL server. **Do not** use `host.docker.internal` for a remote DB.

```properties
# Sink — local Redis container
debezium.sink.type=redis
debezium.sink.redis.address=redis:6379
debezium.sink.redis.message.format=extended

debezium.source.offset.storage=io.debezium.storage.redis.offset.RedisOffsetBackingStore
debezium.source.offset.storage.redis.address=redis:6379

debezium.source.schema.history.internal=io.debezium.storage.redis.history.RedisSchemaHistory
debezium.source.schema.history.internal.redis.address=redis:6379

debezium.source.connector.class=io.debezium.connector.mysql.MySqlConnector

# --- Remote MySQL ---
debezium.source.database.hostname=mysql-prod.example.com
debezium.source.database.port=3306
debezium.source.database.user=debezium_cdc
debezium.source.database.password=STRONG_PASSWORD_HERE

# Unique on THIS MySQL server
debezium.source.database.server.id=5401

debezium.source.topic.prefix=bt_cdc_prod

# Comma-separated tenant DBs
debezium.source.database.include.list=tenant_db_7358,tenant_db_392

# Or omit to capture all tables in those DBs; or list explicitly:
debezium.source.table.include.list=tenant_db_7358.orders,tenant_db_7358.item_titles_orders,tenant_db_392.orders

debezium.source.snapshot.mode=initial
debezium.source.database.allowPublicKeyRetrieval=true
```

**SSL:** if the server requires SSL, add the MySQL connector SSL properties (see [Debezium MySQL connector](https://debezium.io/documentation/reference/stable/connectors/mysql.html#_using_ssl_with_mysql_connector)).

## 5. Redis placement

| Option | Notes |
|--------|--------|
| **Redis next to Debezium** (this compose) | Simplest; expose host port for ops only. |
| **Separate Redis server** (URL + password) | Set **sink**, **offset**, and **schema history** Redis to the **same** host/port/auth — see **§5.1** below. |

### 5.1 Separate Redis server (host, port, password / ACL)

Debezium uses Redis in **three** places; point **all** of them at your server (same host/port; same password/user):

- **Sink** — CDC events → streams (`debezium.sink.redis.*`)
- **Offset storage** — connector position (`debezium.source.offset.storage.redis.*`)
- **Schema history** — DDL history (`debezium.source.schema.history.internal.redis.*`)

**Important — `127.0.0.1`:**  
Inside the **Debezium container**, `127.0.0.1` is **that container**, not your laptop or DB host. Use:

- the Redis server’s **LAN IP / DNS name** reachable from the container, or  
- `host.docker.internal` **only** if Redis listens on the **same machine as Docker** (Linux: `extra_hosts` in compose, as in `docker-compose.external.yml`).

Example **`application.properties`** (adjust host; password is illustrative):

```properties
# --- Remote Redis: use real IP/DNS reachable from the Debezium container (see warning above about 127.0.0.1) ---
# Repeat the SAME host:port and password in sink + offset + schema history.

debezium.sink.type=redis
debezium.sink.redis.address=10.0.0.50:6379
debezium.sink.redis.message.format=extended

# Legacy AUTH: entire secret after redis-cli -a '...'
debezium.sink.redis.password=YOUR_REDIS_PASSWORD

# Redis 6+ ACL (optional — if you use default user with password only, leave user unset)
# debezium.sink.redis.user=my_acl_user
# debezium.sink.redis.password=my_acl_password

# TLS to Redis (if required)
# debezium.sink.redis.ssl.enabled=true

debezium.source.offset.storage=io.debezium.storage.redis.offset.RedisOffsetBackingStore
debezium.source.offset.storage.redis.address=10.0.0.50:6379
debezium.source.offset.storage.redis.password=YOUR_REDIS_PASSWORD

debezium.source.schema.history.internal=io.debezium.storage.redis.history.RedisSchemaHistory
debezium.source.schema.history.internal.redis.address=10.0.0.50:6379
debezium.source.schema.history.internal.redis.password=YOUR_REDIS_PASSWORD
```

**Alternative — env vars (no secrets in file):** Debezium/Quarkus maps env like `DEBEZIUM_SINK_REDIS_PASSWORD` — see [Debezium Server configuration](https://debezium.io/documentation/reference/stable/operations/debezium-server.html). You can set `DEBEZIUM_SINK_REDIS_ADDRESS`, matching offset/schema vars, in `docker-compose` `environment:`.

Test from the **same host that runs Docker** (not inside the container) first:

```bash
redis-cli -h 10.0.0.50 -p 6379 -a 'YOUR_REDIS_PASSWORD' PING
```

Then test from **inside** the Debezium container after `up` (replace host):

```bash
docker compose -f docker-compose.external.yml exec debezium sh -c 'command -v redis-cli || true'
# If redis-cli not in image, rely on Debezium logs; or run a throwaway redis:alpine on same network.
```

**Compose:** If Redis is **only** remote, you can **remove** the `redis` service from `docker-compose.external.yml` and remove `depends_on: redis` from `debezium`, or run:

`docker compose -f docker-compose.external.yml up -d debezium`

after editing the file so Debezium does not wait for a local Redis container.

## 6. Streams naming

Unchanged: **`<topic.prefix>.<database>.<table>`**  
Example: `bt_cdc_prod.tenant_db_7358.orders`

## 7. Restart after config change

After editing **`application.properties`** (new tenant DB, new table, or any connector setting), reload the connector:

```bash
docker compose -f docker-compose.external.yml restart debezium
docker compose -f docker-compose.external.yml logs -f debezium
```

If something is stuck or you need a clean container:

```bash
docker compose -f docker-compose.external.yml up -d --force-recreate debezium
```

## 8. Health

```bash
curl -s http://localhost:18080/q/health
```

(Adjust host/port if you changed `DEBEZIUM_HTTP_PORT`.)

## 9. Checklist

- [ ] MySQL reachable from CDC host (`mysql` client test).
- [ ] Binlog ROW + replication user.
- [ ] `topic.prefix`, `database.include.list`, `table.include.list` correct.
- [ ] `database.server.id` unique on MySQL.
- [ ] Firewall / security groups open for **MySQL** and **Redis** from the Debezium host.
- [ ] Redis: **sink + offset + schema history** all use the same `address` / `password` / `user`.
- [ ] Secrets not committed to git.

## 10. Property reference (Redis)

| Setting | Purpose |
|---------|--------|
| `debezium.sink.redis.address` | `host:port` for CDC stream writes |
| `debezium.sink.redis.user` / `password` | ACL or legacy `AUTH` |
| `debezium.source.offset.storage.redis.address` | Same server — offsets |
| `debezium.source.offset.storage.redis.password` | Match sink |
| `debezium.source.schema.history.internal.redis.address` | Same server — schema history |
| `debezium.source.schema.history.internal.redis.password` | Match sink |

See [Debezium Server — Redis sink](https://debezium.io/documentation/reference/stable/operations/debezium-server.html) for SSL, cluster mode, and tuning.
