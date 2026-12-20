#!/usr/bin/env bash
# aide_check.sh - AIDE 무결성 점검 실행 → 로그 + Prometheus 지표 (cron 으로 하루 한 번)
set -uo pipefail
CONF=/etc/aide/aide-hardening.conf
LOG_DIR=/var/log/aide
PROM=/var/lib/prometheus/node-exporter/security_aide.prom
mkdir -p "$LOG_DIR"; chmod 700 "$LOG_DIR"
LOG="$LOG_DIR/aide-check-$(date +%F_%H%M%S).log"
aide --config="$CONF" --check > "$LOG" 2>&1
rc=$?
# 종료 코드: 0 변경 없음 / 1·2·4 비트 = 추가·삭제·변경 있음 / 14 이상 = 오류
ok=1; (( rc >= 14 )) && ok=0
num() { sed -n "s/^ *$1:[[:space:]]*\([0-9]*\).*/\1/p" "$LOG" | head -n 1; }
added="$(num 'Added entries')"; removed="$(num 'Removed entries')"; changed="$(num 'Changed entries')"
if [[ -d "$(dirname "$PROM")" ]]; then
  tmp="$(mktemp "$(dirname "$PROM")/.aide.XXXX")"
  {
    echo "# HELP aide_check_success AIDE 점검 실행 성공 여부 (1=성공)"
    echo "aide_check_success $ok"
    echo "# HELP aide_last_check_timestamp_seconds 마지막 AIDE 점검 시각"
    echo "aide_last_check_timestamp_seconds $(date +%s)"
    echo "# HELP aide_changed_entries 기준 DB 대비 추가·삭제·변경된 항목 수"
    echo "aide_changed_entries{change=\"added\"} ${added:-0}"
    echo "aide_changed_entries{change=\"removed\"} ${removed:-0}"
    echo "aide_changed_entries{change=\"changed\"} ${changed:-0}"
  } > "$tmp"; chmod 644 "$tmp"; mv -f "$tmp" "$PROM"
fi
find "$LOG_DIR" -name 'aide-check-*.log' -mtime +30 -delete
echo "AIDE 점검: rc=$rc 추가 ${added:-0} 삭제 ${removed:-0} 변경 ${changed:-0} → $LOG"
exit $(( rc >= 14 ? 2 : (rc > 0 ? 1 : 0) ))
