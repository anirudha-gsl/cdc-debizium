#!/usr/bin/env bash
# List Redis keys that look like Debezium streams (best-effort; adjust if your Redis has many keys)
set -euo pipefail
cd "$(dirname "$0")/.."
docker compose exec -T redis redis-cli --scan --pattern 'cdc_demo*'
