#!/usr/bin/env bash
#
# db_health_exporter.sh - 서비스 관점의 DB 점검 결과를 Prometheus 지표로 기록
#
# 사용법:
#   ./db_health_exporter.sh [출력파일]
#   기본 출력: /var/lib/prometheus/node-exporter/db_health.prom  (cron 으로 1분마다 실행)
#
# "MySQL 서버가 살아 있다(mysql_up)"와 "서비스가 정상이다"는 다르다.
# 서버는 멀쩡해도 DB 가 삭제되거나 테이블이 깨지면 서비스는 멈춘다. 그래서 실제 서비스가 쓰는 쿼리를
# 읽기 전용 계정(백업 계정)으로 실행해 보고, 성공 여부와 응답 시간을 지표로 남긴다.

set -uo pipefail

OUT="${1:-/var/lib/prometheus/node-exporter/db_health.prom}"
DEFAULTS_FILE="${DB_HEALTH_DEFAULTS_FILE:-$HOME/.my.cnf}"   # 읽기 전용 계정
TIMEOUT=5

# 점검 목록: "DB이름|점검 쿼리" (서비스에서 가장 중요한 조회를 넣는다)
CHECKS=(
  "shop|SELECT COUNT(*) FROM shop.orders"
  "hr|SELECT COUNT(*) FROM hr.employees"
)
# 테스트용: DB_HEALTH_EXTRA="mon_t|SELECT 1 FROM mon_t.t" 를 주면 그 점검만 별도 파일에 기록한다.
# (기본 점검까지 같이 쓰면 두 .prom 파일에 같은 지표가 생겨 node_exporter 가 중복 오류를 낸다)
if [[ -n "${DB_HEALTH_EXTRA:-}" ]]; then CHECKS=("$DB_HEALTH_EXTRA"); fi

TMP="$(mktemp "$(dirname "$OUT")/.db_health.prom.XXXXXX")"
trap 'rm -f -- "$TMP"' EXIT

{
  echo "# HELP db_health_check_success 서비스 점검 쿼리 성공 여부 (1=성공, 0=실패)"
  echo "# TYPE db_health_check_success gauge"
  echo "# HELP db_health_check_duration_seconds 서비스 점검 쿼리 응답 시간"
  echo "# TYPE db_health_check_duration_seconds gauge"
  for c in "${CHECKS[@]}"; do
    db="${c%%|*}"; query="${c#*|}"
    start=$(date +%s.%N)
    if timeout "$TIMEOUT" mysql --defaults-file="$DEFAULTS_FILE" -N -B -e "$query" >/dev/null 2>&1; then ok=1; else ok=0; fi
    dur=$(awk -v s="$start" -v e="$(date +%s.%N)" 'BEGIN { printf "%.3f", e - s }')
    echo "db_health_check_success{db=\"$db\"} $ok"
    echo "db_health_check_duration_seconds{db=\"$db\"} $dur"
  done
} > "$TMP"

chmod 644 "$TMP"
mv -f -- "$TMP" "$OUT"
trap - EXIT
