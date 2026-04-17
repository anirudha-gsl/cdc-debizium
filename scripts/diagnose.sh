#!/usr/bin/env bash
# Quick checks when Redis stream looks empty or CDC seems dead.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

echo "=== docker compose ps ==="
docker compose ps -a

echo ""
echo "=== Debezium last 60 log lines (look for ERROR / Exception) ==="
docker compose logs --tail 60 debezium 2>&1

echo ""
echo "=== Redis: key count and Debezium-related keys ==="
docker compose exec -T redis redis-cli DBSIZE
echo "Keys matching cdc / demo / debezium (may be slow if many keys):"
docker compose exec -T redis redis-cli --scan --pattern '*cdc*' | head -50
docker compose exec -T redis redis-cli --scan --pattern '*demo*' | head -50
docker compose exec -T redis redis-cli --scan --pattern '*debezium*' | head -20

echo ""
echo "=== Expected stream: cdc_demo.demo.orders ==="
docker compose exec -T redis redis-cli EXISTS cdc_demo.demo.orders
docker compose exec -T redis redis-cli TYPE cdc_demo.demo.orders || true
docker compose exec -T redis redis-cli XLEN cdc_demo.demo.orders 2>&1 || true

echo ""
echo "=== Health (Debezium HTTP, default host port 18080) ==="
curl -s -o /dev/null -w "HTTP %{http_code}\n" http://127.0.0.1:18080/q/health 2>/dev/null || echo "curl failed (set DEBEZIUM_HTTP_PORT if you mapped a different port)"
