#!/usr/bin/env bash
# Read a few CDC entries from the Debezium Redis stream for demo.orders
set -euo pipefail
STREAM="${1:-cdc_demo.demo.orders}"
COUNT="${2:-5}"
echo "XRANGE $STREAM - + COUNT $COUNT"
docker compose -f "$(dirname "$0")/../docker-compose.yml" exec -T redis redis-cli XRANGE "$STREAM" - + COUNT "$COUNT"
