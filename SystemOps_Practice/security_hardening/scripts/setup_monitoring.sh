#!/usr/bin/env bash
#
# setup_monitoring.sh - 보안 지표 수집과 정기 점검을 root cron 에 등록 (한 번만, 다시 실행해도 안전)
#
#   sudo ./scripts/setup_monitoring.sh
#
#   - 1분마다: exporters/security_exporter.sh (방화벽·fail2ban·SSH 인증 실패)
#   - 매주 월요일 05:00: audit/kisa_audit.sh (취약점 점검 → 리포트 + security_audit.prom)
#   (AIDE 무결성 점검은 harden.sh 가 /etc/cron.d/aide-check 로 매일 03:40 등록)

set -euo pipefail
[[ $EUID -eq 0 ]] || { echo "root 로 실행하세요" >&2; exit 2; }
DIR="$(cd "$(dirname "$0")/.." && pwd)"

cat > /etc/cron.d/security-monitoring <<EOF
# 보안 지표·정기 점검 (security_hardening/scripts/setup_monitoring.sh 가 생성)
SHELL=/bin/bash
PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
* * * * * root $DIR/exporters/security_exporter.sh >/dev/null 2>&1
0 5 * * 1 root $DIR/audit/kisa_audit.sh >/var/log/security_audit/cron.log 2>&1
EOF
chmod 644 /etc/cron.d/security-monitoring
"$DIR/exporters/security_exporter.sh"
echo "등록 완료: /etc/cron.d/security-monitoring"
grep -v '^#' /var/lib/prometheus/node-exporter/security.prom
