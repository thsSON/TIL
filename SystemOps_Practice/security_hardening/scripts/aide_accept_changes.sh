#!/usr/bin/env bash
#
# aide_accept_changes.sh - 승인된 변경을 AIDE 기준 DB 에 반영 (변경 관리 절차)
#
#   sudo ./scripts/aide_accept_changes.sh "변경 사유 (예: CHG-123 보안 패치)"
#
# 패치·설정 변경 뒤 AIDE 가 "변경"을 계속 알리지 않도록 기준 DB 를 갱신한다.
# 무조건 갱신하면 침해로 인한 변경까지 덮어쓰므로, 반드시 변경 내역을 확인한 뒤 사유와 함께 기록한다.

set -euo pipefail
[[ $EUID -eq 0 ]] || { echo "root 로 실행하세요" >&2; exit 2; }
REASON="${1:?변경 사유를 입력하세요}"
CONF=/etc/aide/aide-hardening.conf
LOG=/var/log/aide/accepted_changes.log

echo "== 기준 DB 대비 변경 내역"
# 요약 숫자 + 파일별 한 줄 (예: "f   +  : /etc/cron.d/x" 추가, "f > ... : /etc/y" 변경, "f   -  : /etc/z" 삭제)
aide --config="$CONF" --check | grep -E '^[[:space:]]*(Added|Removed|Changed) entries:[[:space:]]*[0-9]|^[fdlbcps][^:]*: /' || echo "  변경 없음"

aide --config="$CONF" --update >/dev/null 2>&1 || true   # 변경이 있으면 종료 코드가 0 이 아님
mv -f /var/lib/aide/aide.db.new /var/lib/aide/aide.db
printf '%s\t%s\t%s\n' "$(date '+%F %T')" "${SUDO_USER:-root}" "$REASON" >> "$LOG"
/usr/local/sbin/aide_check.sh
echo "기준 DB 갱신 완료. 승인 기록: $LOG"
