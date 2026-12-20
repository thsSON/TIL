#!/usr/bin/env bash
#
# offsite.sh - 로컬 백업을 원격 백업 서버(restic)로 암호화 전송 (3-2-1 원칙의 "다른 장소 1개")
#
# 사용법:
#   ./offsite.sh [-c 설정파일]          백업 전송 + 저장소 검사
#   ./offsite.sh [-c 설정파일] --init   원격 저장소 최초 생성 (한 번만)
#
# 동작:
#   - $BACKUP_ROOT 의 daily/weekly/monthly 를 restic 으로 전송 (클라이언트에서 암호화 후 전송, 중복 제거)
#   - 전송 후 restic check 로 저장소 구조 검사
#   - 결과를 offsite_status 에 기록 (모니터링 연동용), 실패하면 Slack 알림
#   - 오래된 스냅샷 정리는 하지 않음: 백업 서버가 append-only 라서 운영 서버는 삭제할 수 없음
#     (정리는 백업 서버 쪽 offsite_prune.sh 가 담당)
#
# 종료 코드: 0 성공 / 1 전송 또는 검사 실패 / 2 설정·환경 오류

set -Eeuo pipefail
umask 077

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
readonly SCRIPT_DIR
CONFIG_FILE="${BACKUP_CONF:-$SCRIPT_DIR/backup.conf}"
MODE="backup"

BACKUP_ROOT="/var/backups/mysql"
RESTIC_ENV_FILE="$HOME/.restic.env"   # 저장소 주소, 접속 계정, 암호화 비밀번호 파일 위치
RESTIC_TAG="mysql"                    # 스냅샷 태그 (restore.sh -o 와 백업 서버 정리 작업이 이 태그로 찾음)
RESTIC_TIMEOUT=60                     # 저장소 접속 확인 제한 시간(초). restic 은 접속 실패 시 오래 재시도함
SLACK_WEBHOOK_URL=""
LOG_FILE=""
STATUS_FILE=""

log() {
  local line
  line="$(date '+%F %T') [$1] ${*:2}"
  if [[ "$1" == "INFO" ]]; then printf '%s\n' "$line"; else printf '%s\n' "$line" >&2; fi
  if [[ -n "$LOG_FILE" ]]; then printf '%s\n' "$line" >> "$LOG_FILE"; fi
}

notify() {
  [[ -n "$SLACK_WEBHOOK_URL" ]] || return 0
  local text="${1//\"/\\\"}"
  printf 'url = "%s"\n' "$SLACK_WEBHOOK_URL" \
    | curl -fsS -m 10 -K - -H 'Content-Type: application/json' \
        --data "{\"text\":\":rotating_light: [원격 백업 실패] $(hostname) - $text\"}" >/dev/null \
    || log WARN "Slack 알림 전송 실패"
}

write_status() {
  [[ -n "$STATUS_FILE" ]] || return 0
  local result="$1" snapshot="${2:-}" added="${3:-0}" last_success=0 now
  now="$(date +%s)"
  if [[ -f "$STATUS_FILE" ]]; then
    last_success="$(sed -n 's/^last_success_epoch=//p' "$STATUS_FILE")"; last_success="${last_success:-0}"
  fi
  [[ "$result" == "SUCCESS" ]] && last_success="$now"
  {
    echo "last_run_time=$(date '+%F %T')"
    echo "last_run_epoch=$now"
    echo "last_result=$result"
    echo "last_success_epoch=$last_success"
    echo "snapshot_id=$snapshot"
    echo "data_added_bytes=$added"
    echo "duration_seconds=$SECONDS"
  } > "$STATUS_FILE.tmp" && mv -f "$STATUS_FILE.tmp" "$STATUS_FILE"
}

fail() {
  local message="$1" code="${2:-1}"
  log ERROR "$message"
  write_status FAILURE
  notify "$message"
  exit "$code"
}

parse_args() {
  while (( $# )); do
    case "$1" in
      -c) CONFIG_FILE="$2"; shift 2 ;;
      --init) MODE="init"; shift ;;
      -h|--help) sed -n '3,7p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
      *) echo "알 수 없는 옵션: $1" >&2; exit 2 ;;
    esac
  done
}

load_config() {
  # shellcheck source=/dev/null
  [[ -f "$CONFIG_FILE" ]] && source "$CONFIG_FILE"
  if [[ -d "$BACKUP_ROOT/logs" && -w "$BACKUP_ROOT/logs" ]]; then
    LOG_FILE="$BACKUP_ROOT/logs/offsite.log"
    STATUS_FILE="$BACKUP_ROOT/offsite_status"
  fi

  command -v restic >/dev/null 2>&1 || fail "restic 이 설치되어 있지 않습니다" 2
  [[ -r "$RESTIC_ENV_FILE" ]] || fail "restic 설정 파일을 읽을 수 없습니다: $RESTIC_ENV_FILE" 2
  local perm
  perm="$(stat -c '%a' "$RESTIC_ENV_FILE")"
  [[ "$perm" == "600" || "$perm" == "400" ]] || log WARN "restic 설정 파일 권한이 $perm 입니다. chmod 600 을 권장합니다"

  # export 가 붙지 않은 KEY=VALUE 파일이므로 set -a 로 읽어서 restic 에 환경 변수로 넘긴다
  set -a
  # shellcheck source=/dev/null
  source "$RESTIC_ENV_FILE"
  set +a
  [[ -n "${RESTIC_REPOSITORY:-}" ]] || fail "RESTIC_REPOSITORY 가 설정되지 않았습니다" 2
  [[ -n "${RESTIC_PASSWORD_FILE:-}${RESTIC_PASSWORD:-}" ]] || fail "restic 암호화 비밀번호가 설정되지 않았습니다" 2
}

# 저장소 주소에 섞여 있을 수 있는 비밀번호를 로그에 남기지 않는다
repo_display() { sed -E 's#(://[^:/]+):[^@]+@#\1:***@#' <<< "$RESTIC_REPOSITORY"; }

do_init() {
  if restic cat config >/dev/null 2>&1; then
    log INFO "이미 초기화된 저장소입니다: $(repo_display)"
    exit 0
  fi
  restic init 2>&1 | grep '^created' || true
  restic cat config >/dev/null 2>&1 || fail "저장소 초기화 실패: $(repo_display)" 2
  log INFO "저장소 초기화 완료: $(repo_display)"
}

do_backup() {
  log INFO "===== 원격 백업 시작 → $(repo_display) ====="

  local -a paths=()
  local d
  for d in daily weekly monthly; do
    [[ -d "$BACKUP_ROOT/$d" ]] && paths+=("$BACKUP_ROOT/$d")
  done
  (( ${#paths[@]} > 0 )) || fail "전송할 백업 디렉토리가 없습니다: $BACKUP_ROOT" 2
  if [[ -z "$(find "${paths[@]}" -type f -name '*.sql.gz' -print -quit)" ]]; then
    fail "전송할 백업 파일이 없습니다 (로컬 백업이 먼저 성공해야 합니다)" 2
  fi

  # 저장소 접속 확인을 먼저 해서, 서버 장애와 백업 실패를 구분해 알린다
  local err
  if ! err="$(timeout "$RESTIC_TIMEOUT" restic cat config 2>&1 >/dev/null)"; then
    [[ -n "$err" ]] || err="${RESTIC_TIMEOUT}초 안에 응답 없음"
    fail "원격 저장소에 접속할 수 없습니다: $(repo_display) ($(tr '\n' ' ' <<< "$err" | cut -c1-200))"
  fi

  local out summary
  if ! out="$(restic backup --tag "$RESTIC_TAG" --exclude '*.partial' --json "${paths[@]}" 2>&1)"; then
    fail "restic backup 실패: $(grep -v '"message_type":"status"' <<< "$out" | tail -n 3 | tr '\n' ' ' | cut -c1-300)"
  fi
  summary="$(grep '"message_type":"summary"' <<< "$out" | tail -n 1)"
  local snapshot added files_new
  snapshot="$(sed -E 's/.*"snapshot_id":"([0-9a-f]{8}).*/\1/' <<< "$summary")"
  added="$(sed -E 's/.*"data_added":([0-9]+).*/\1/' <<< "$summary")"
  files_new="$(sed -E 's/.*"files_new":([0-9]+).*/\1/' <<< "$summary")"
  log INFO "스냅샷 $snapshot 생성 (새 파일 ${files_new}개, 전송 ${added}B)"

  if ! out="$(restic check 2>&1)"; then
    fail "저장소 검사(restic check) 실패: $(tail -n 3 <<< "$out" | tr '\n' ' ')"
  fi
  log INFO "저장소 검사 통과 (restic check)"

  write_status SUCCESS "$snapshot" "$added"
  log INFO "===== 원격 백업 완료 (${SECONDS}초) ====="
}

main() {
  parse_args "$@"
  load_config
  case "$MODE" in
    init) do_init ;;
    backup) do_backup ;;
  esac
}

main "$@"
