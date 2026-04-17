# CDC demo: MySQL → Debezium Server → Redis Streams

Self-contained Docker stack (separate from BT app code) to learn **change data capture** with **Redis Streams** as the sink.

### Repo workflow (clone first, then sync from `bt-app`)

Use this when you maintain a copy under another tree (for example `bt-app/cdc-redis-demo`) and want to publish to GitHub.

1. **Clone** this repository (SSH or HTTPS):

   ```bash
   git clone git@github.com:anirudha-gsl/cdc-debizium.git
   cd cdc-debizium
   ```

2. **Copy** the latest demo files from `bt-app` into the clone (omit the nested `.git` folder if one exists). This repository includes a checked-in `debezium/config/application.properties` (placeholder DB password). If your local copy has **real** secrets, either avoid committing after sync or use `--exclude='debezium/config/application.properties'` when rsyncing.

   ```bash
   rsync -avc \
     --exclude='.git/' \
     /path/to/bt-app/cdc-redis-demo/ \
     ./ 
   ```

3. **Commit and push**:

   ```bash
   git status
   git add -A
   git commit -m "Sync CDC demo from bt-app"
   git push origin main
   ```

After the first push, work **in the clone** for Git operations, or repeat the `rsync` + `commit` + `push` steps whenever you change files under `bt-app`.

## What runs

| Service   | Host port (default) | Role |
|-----------|------------------------|------|
| MySQL 8   | **13306** (not 3306) | Source DB with **ROW** binlog enabled |
| Redis 7   | **16379** (not 6379) | **Streams** + Debezium offset/schema metadata |
| Debezium Server | **18080** (not 8080) | Reads binlog, writes CDC events to Redis |

Inside the Docker network, services still use `redis:6379` and `mysql:3306`. Only **published** host ports change below.

**From your host**, connect to Redis CLI with:

`redis-cli -p 16379` (or whatever you set in `REDIS_HOST_PORT`).

**From your host**, connect to MySQL with:

`mysql -h 127.0.0.1 -P 13306 -uappuser -pappsecret demo` (or whatever you set in `MYSQL_HOST_PORT`).

## Prerequisites

- Docker + Docker Compose v2

### Port conflicts

If `docker compose up` fails with **Bind for 0.0.0.0:… failed: port is already allocated**, pick a free port:

```bash
cp .env.example .env
# Edit .env — e.g. REDIS_HOST_PORT=26379
docker compose up -d
```

Default host ports avoid common locals: **13306** instead of **3306** (MySQL), **16379** instead of **6379** (Redis).

## Quick start

```bash
cd cdc-redis-demo
docker compose up -d
```

Wait until Debezium finishes the initial snapshot (check logs):

```bash
docker compose logs -f debezium
```

Health:

```bash
curl -s http://localhost:18080/q/health | head
```

## See events in Redis

Default stream name for the sample table follows Debezium’s usual pattern:

`cdc_demo.demo.orders`

List matching keys:

```bash
chmod +x scripts/list-streams.sh scripts/print-stream-sample.sh
./scripts/list-streams.sh
```

Print the first few stream entries (JSON payloads in the `value` field in **extended** format):

```bash
./scripts/print-stream-sample.sh cdc_demo.demo.orders 10
```

Or manually:

```bash
docker compose exec redis redis-cli XRANGE cdc_demo.demo.orders - + COUNT 5
```

## Generate a new change

```bash
docker compose exec mysql mysql -uappuser -pappsecret demo -e \
  "UPDATE orders SET status='paid' WHERE order_ref='SO-1001';"
```

Then read the tail of the stream (new entries):

```bash
docker compose exec redis redis-cli XREVRANGE cdc_demo.demo.orders + - COUNT 3
```

## Pointing at BT-app tenant MySQL (external database)

BT uses **per-company MySQL databases** (tenant = a database name and connection your app resolves, e.g. via `DbResolver` / `app/Config`). For **Workbench or any MySQL client**, use the same **host**, **port**, **database name**, and **credentials** your environment uses for that company (from local `.env`, `database.php`, or your team’s connection docs). That is unrelated to Docker; it is normal MySQL access.

To run **this CDC stack** against that server (Debezium reads **binlog**):

1. **Server prerequisites (DBA)**  
   - Binary logging enabled, **`binlog_format=ROW`** (and typically `binlog_row_image=FULL`).  
   - A **dedicated user** for Debezium with at least:  
     `SELECT`, `RELOAD`, `SHOW DATABASES`, `REPLICATION SLAVE`, `REPLICATION CLIENT` on the right scope (often `*.*` for hosted MySQL; confirm with DBA).  
   - A **`database.server.id`** for Debezium that is **unique on that MySQL instance** (must not clash with replicas or other connectors).

2. **Use the “external MySQL” compose file** (only **Redis + Debezium**, no bundled MySQL):

   ```bash
   # Edit debezium/config/application.properties (already in repo), or copy from application-external.example.properties
   # Set: hostname, port, user, password, database.include.list, table.include.list,
   #      topic.prefix (e.g. bt_company_acme), database.server.id
   docker compose -f docker-compose.external.yml up -d
   docker compose -f docker-compose.external.yml logs -f debezium
   ```

3. **Hostname from inside the Debezium container**  
   - MySQL on the **same machine** as Docker, listening on `127.0.0.1:3306`: use **`host.docker.internal`** as hostname (supported via `extra_hosts` in `docker-compose.external.yml` on Linux).  
   - MySQL on **another host** (staging IP, cloud): set `debezium.source.database.hostname` to that **IP or DNS name** (must be reachable from the container; VPN/firewall rules apply).  
   - Full checklist + config template for a **dedicated MySQL server**: see **[SEPARATE-MYSQL-SERVER.md](SEPARATE-MYSQL-SERVER.md)**.

4. **Redis stream names** become `<topic.prefix>.<database>.<table>` — match `topic.prefix` in config when you `XREVRANGE` / debug.

5. **Secrets:** the repo includes a starter `debezium/config/application.properties` with a **placeholder** password. Set a real `debezium.source.database.password` before connecting to MySQL, and **never push** production credentials to a public remote (use a private fork, env-based config, or local-only overrides).

To go back to the **bundled tutorial** MySQL, reset `debezium/config/application.properties` to the committed defaults and use `docker compose up -d` (default `docker-compose.yml`).

### `Access denied for user 'CHANGE_ME…'` or `'debezium_cdc'`

The example file is a template. **Edit** `debezium/config/application.properties` and set a **real** `debezium.source.database.user` / `password`. The BT **app** database user usually **cannot** replicate; create a **dedicated** MySQL user with `REPLICATION SLAVE`, `REPLICATION CLIENT`, etc. (see comments in `application-external.example.properties`), then `docker compose -f docker-compose.external.yml up -d --force-recreate debezium`.

If you still see access denied, the server may require `'user'@'%'` or a host pattern that matches Docker’s bridge IP (`172.x.x.x`).

## Configuration

- Compose: `docker-compose.yml` (bundled MySQL) or `docker-compose.external.yml` (Redis + Debezium only)
- Debezium: `debezium/config/application.properties`
- Example for external BT DB: `debezium/config/application-external.example.properties`
- MySQL init (demo only): `mysql/init.sql`

## Reset everything

```bash
docker compose down -v
docker compose up -d
```

`-v` drops named volumes so MySQL re-runs `init.sql` and Debezium re-snapshots.

## Debezium exits with `topic.prefix` required

If logs show `The 'topic.prefix' value is invalid: A value is required`, the MySQL connector (Debezium 3.x) needs **`debezium.source.topic.prefix`** in `debezium/config/application.properties` (this demo sets it to `cdc_demo`). Recreate the Debezium container after editing:

```bash
docker compose up -d --force-recreate debezium
docker compose logs -f debezium
```

If the connector still fails, reset volumes and try again: `docker compose down -v && docker compose up -d`.

## Troubleshooting: `XREVRANGE` returns empty

Your DB row can update while **Redis has no stream entries** if Debezium never wrote there (connector error, wrong key name, or stale state).

1. **Confirm the stream key exists and length**

   ```bash
   docker compose exec redis redis-cli TYPE cdc_demo.demo.orders
   docker compose exec redis redis-cli XLEN cdc_demo.demo.orders
   ```

   - `none` / `XLEN` error → key missing → Debezium did not create the stream (or name differs).
   - `stream` and `XLEN 0` → stream exists but empty (connector stuck or no events processed yet).

2. **Run the diagnostic script**

   ```bash
   chmod +x scripts/diagnose.sh
   ./scripts/diagnose.sh
   ```

   Check **Debezium logs** for `ERROR`, `Exception`, or MySQL/Redis connection failures.

3. **Full reset** (wipes demo DB + Redis + Debezium state, then re-snapshots)

   ```bash
   docker compose down -v
   docker compose up -d
   docker compose logs -f debezium
   ```

   Wait until snapshot finishes, then run your `UPDATE` again and re-check `XREVRANGE`.

4. **Debezium HTTP** defaults to host **18080** → `http://localhost:18080/q/health`. If the container exits or never starts, nothing is written to Redis. Override with `DEBEZIUM_HTTP_PORT` in `.env` if needed.

## Notes

- This is a **tutorial topology**, not production sizing (retention, memory, HA, security).
- BT’s real schema would use a wider `table.include.list` and multi-tenant DB strategy separately.
- Debezium stores **offsets** and **schema history** in Redis under internal keys (see Debezium docs for `metadata:debezium:*` patterns).
