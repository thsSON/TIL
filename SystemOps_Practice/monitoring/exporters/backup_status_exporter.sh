#!/usr/bin/env bash
#
# backup_status_exporter.sh - Phase 1 백업 상태 파일을 Prometheus 지표로 변환
#
# 사용법:
#   ./backup_status_exporter.sh [BACKUP_ROOT] [출력파일]
#   기본값: /var/backups/mysql  →  /var/lib/prometheus/node-exporter/backup.prom
#
# node_exporter 의 textfile collector 가 출력 파일을 읽어서 Prometheus 로 넘깁니다.
# cron 으로 1분마다 실행합니다. 이 스크립트가 멈추면 파일 수정 시각(node_textfile_mtime_seconds)이
# 오래되므로, 그것도 알림(BackupMetricsStale)으로 감시합니다.
#
# 읽는 파일 (모두 같은 키 형식):
#   backup_status (local) / offsite_status (offsite) / restore_status (restore_test)
#
# 환경 변수 BACKUP_TYPES: 이 서버에서 실제로 운영하는 작업 (기본: 셋 다)
#   예) 원격 백업·복원 테스트가 없는 서버: BACKUP_TYPES="local"
#   운영하지 않는 작업까지 "상태 파일 없음"으로 보고하면 BackupStatusMissing 오탐이 생긴다 (새 서버 추가 때 발견)

set -euo pipefail

BACKUP_ROOT="${1:-/var/backups/mysql}"
BACKUP_TYPES="${BACKUP_TYPES:-local offsite restore_test}"
OUT="${2:-/var/lib/prometheus/node-exporter/backup.prom}"

declare -A FILES=(
  [local]="$BACKUP_ROOT/backup_status"
  [offsite]="$BACKUP_ROOT/offsite_status"
  [restore_test]="$BACKUP_ROOT/restore_status"
)

get() { sed -n "s/^$1=//p" "$2" | head -n 1; }
num() { [[ "$1" =~ ^[0-9]+(\.[0-9]+)?$ ]] && echo "$1" || echo 0; }

TMP="$(mktemp "$(dirname "$OUT")/.backup.prom.XXXXXX")"
trap 'rm -f -- "$TMP"' EXIT

{
  echo "# HELP backup_status_file_present 상태 파일 존재 여부 (0이면 해당 작업이 한 번도 실행되지 않았거나 파일 유실)"
  echo "# TYPE backup_status_file_present gauge"
  echo "# HELP backup_last_success 마지막 실행 결과 (1=성공, 0=실패 또는 일부 실패)"
  echo "# TYPE backup_last_success gauge"
  echo "# HELP backup_last_run_timestamp_seconds 마지막 실행 시각 (Unix time)"
  echo "# TYPE backup_last_run_timestamp_seconds gauge"
  echo "# HELP backup_last_success_timestamp_seconds 마지막 성공 시각 (Unix time, 0이면 성공 기록 없음)"
  echo "# TYPE backup_last_success_timestamp_seconds gauge"
  echo "# HELP backup_duration_seconds 마지막 실행 소요 시간"
  echo "# TYPE backup_duration_seconds gauge"

  for type in $BACKUP_TYPES; do
    [[ -n "${FILES[$type]:-}" ]] || continue
    f="${FILES[$type]}"
    if [[ ! -r "$f" ]]; then
      echo "backup_status_file_present{type=\"$type\"} 0"
      continue
    fi
    result="$(get last_result "$f")"
    success=0; [[ "$result" == "SUCCESS" ]] && success=1
    echo "backup_status_file_present{type=\"$type\"} 1"
    echo "backup_last_success{type=\"$type\",result=\"${result:-UNKNOWN}\"} $success"
    echo "backup_last_run_timestamp_seconds{type=\"$type\"} $(num "$(get last_run_epoch "$f")")"
    echo "backup_last_success_timestamp_seconds{type=\"$type\"} $(num "$(get last_success_epoch "$f")")"
    echo "backup_duration_seconds{type=\"$type\"} $(num "$(get duration_seconds "$f")")"
  done

  if [[ " $BACKUP_TYPES " == *" local "* && -r "${FILES[local]}" ]]; then
    echo "# HELP backup_local_size_bytes 마지막 로컬 백업의 전체 크기"
    echo "# TYPE backup_local_size_bytes gauge"
    echo "backup_local_size_bytes $(num "$(get total_bytes "${FILES[local]}")")"
    echo "# HELP backup_local_db_failed 마지막 로컬 백업에서 실패한 DB 수"
    echo "# TYPE backup_local_db_failed gauge"
    echo "backup_local_db_failed $(num "$(get db_failed "${FILES[local]}")")"
  fi

  echo "# HELP backup_files 보관 중인 백업 파일 수"
  echo "# TYPE backup_files gauge"
  for tier in daily weekly monthly; do
    echo "backup_files{tier=\"$tier\"} $(find "$BACKUP_ROOT/$tier" -maxdepth 1 -name '*.sql.gz' 2>/dev/null | wc -l)"
  done
} > "$TMP"

# node_exporter 가 반쯤 쓰인 파일을 읽지 않도록 같은 디렉토리 안에서 이름만 바꾼다 (원자적)
chmod 644 "$TMP"
mv -f -- "$TMP" "$OUT"
trap - EXIT
