#!/usr/bin/env bash
#
# offsite_prune.sh - [백업 서버 쪽 관리 작업] 오래된 스냅샷 정리 + 전체 데이터 검사
#
# 사용법:
#   ./offsite_prune.sh            보관 정책 적용(forget --prune) + restic check --read-data
#   ./offsite_prune.sh --dry-run  지울 대상만 출력
#
# 운영 서버는 append-only 권한이라 스냅샷을 지울 수 없습니다. 정리는 백업 서버 관리자가
# 저장소 디렉토리에 직접 접근해서 수행합니다. 실습에서는 docker compose 의 offsite-admin 서비스가
# 그 역할을 합니다 (실제 환경에서는 백업 서버의 cron 에 등록).

set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
cd "$SCRIPT_DIR"

# 로컬 보관 정책(일간 7 / 주간 4 / 월간 3)과 맞춘다
KEEP_OPTS=(--keep-daily 7 --keep-weekly 4 --keep-monthly 3)
DRY_RUN=()
[[ "${1:-}" == "--dry-run" ]] && DRY_RUN=(--dry-run)

admin() { docker compose --profile admin run --rm -T offsite-admin "$@"; }

echo "$(date '+%F %T') [INFO] 보관 정책 적용: ${KEEP_OPTS[*]} ${DRY_RUN[*]}"
admin forget --tag "${RESTIC_TAG:-mysql}" --group-by host,tags "${KEEP_OPTS[@]}" --prune "${DRY_RUN[@]}"

if (( ${#DRY_RUN[@]} == 0 )); then
  # 저장된 데이터를 실제로 모두 읽어서 손상 여부까지 확인 (평소 offsite.sh 의 check 는 구조만 검사)
  echo "$(date '+%F %T') [INFO] 전체 데이터 검사 (restic check --read-data)"
  admin check --read-data
fi
echo "$(date '+%F %T') [INFO] 완료"
