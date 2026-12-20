#!/usr/bin/env bash
# capture_dashboard.sh - Grafana 대시보드를 PNG 로 저장 (README·증거용)
# 사용법: docker compose --profile render up -d renderer
#         ./scripts/capture_dashboard.sh [출력파일] [시간범위(기본 now-1h)]
set -euo pipefail
cd "$(dirname "$0")/.."
OUT="${1:-evidence/dashboard_$(date +%F_%H%M).png}"
FROM="${2:-now-1h}"
PW="$(sed -n 's/^GRAFANA_ADMIN_PASSWORD=//p' .env)"
mkdir -p "$(dirname "$OUT")"
curl -sf -u "admin:$PW" -o "$OUT" \
  "http://localhost:3000/render/d/systemops-overview?orgId=1&from=$FROM&to=now&width=1600&height=1750&tz=Asia%2FSeoul&kiosk"
file "$OUT"
