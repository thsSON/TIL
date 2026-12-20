#!/usr/bin/env bash
#
# backup.sh - MySQL 자동 백업 스크립트
#
# 사용법:
#   ./backup.sh [-c 설정파일] [-h]
#   (설정 파일 기본값: 스크립트와 같은 폴더의 backup.conf, 또는 환경변수 BACKUP_CONF)
#
# 기능:
#   - DB별 mysqldump → gzip 압축, 실행 시각이 들어간 파일명으로 저장
#   - 백업 검증: gzip 무결성, 덤프 완료 표시, 최소 크기 + sha256 체크섬
#   - 일간/주간/월간 보관 정책 (날짜가 아닌 "개수" 기준으로 정리)
#   - 중복 실행 방지 잠금, 디스크 여유 공간 확인
#   - 로그 기록, 모니터링용 상태 파일 기록, Slack 알림
#
# 종료 코드:
#   0 성공 / 1 일부 또는 전체 DB 백업 실패 / 2 설정·환경 오류 / 3 이미 실행 중

set -Eeuo pipefail
umask 077

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
readonly SCRIPT_DIR

# ---------------------------------------------------------------------------
# 기본 설정 (설정 파일에서 덮어쓸 수 있음)
# ---------------------------------------------------------------------------
CONFIG_FILE="${BACKUP_CONF:-$SCRIPT_DIR/backup.conf}"

BACKUP_ROOT="/var/backups/mysql"
MYSQL_DEFAULTS_FILE="$HOME/.my.cnf"
DATABASES="all"
EXCLUDE_DATABASES="information_schema performance_schema sys mysql"
MYSQLDUMP_OPTS="--single-transaction --quick --routines --triggers --events --hex-blob --no-tablespaces"

RETENTION_DAILY=7
RETENTION_WEEKLY=4
RETENTION_MONTHLY=3
WEEKLY_DAY=7        # 1(월) ~ 7(일)
MONTHLY_DAY=1       # 1 ~ 28

MIN_FREE_MB=1024
MIN_BACKUP_BYTES=100

LOG_FILE=""         # 비우면 $BACKUP_ROOT/logs/backup.log
STATUS_FILE=""      # 비우면 $BACKUP_ROOT/backup_status
SLACK_WEBHOOK_URL=""
NOTIFY_ON_SUCCESS="false"

# ---------------------------------------------------------------------------
# 실행 중 상태
# ---------------------------------------------------------------------------
LOG_READY=0
LOCK_DIR=""
LOCK_ACQUIRED=0
CURRENT_TMP=""
TIMESTAMP=""
DOW=""
DOM=""

# ---------------------------------------------------------------------------
# 공통 함수
# ---------------------------------------------------------------------------
usage() {
  sed -n '3,7p' "$0" | sed 's/^# \{0,1\}//'
}

log() {
  local level="$1"; shift
  local line
  line="$(date '+%F %T') [$level] $*"
  if [[ "$level" == "INFO" ]]; then
    printf '%s\n' "$line"
  else
    printf '%s\n' "$line" >&2
  fi
  if (( LOG_READY )); then
    printf '%s\n' "$line" >> "$LOG_FILE"
  fi
}

json_escape() {
  local s="$1"
  s="${s//\\/\\\\}"
  s="${s//\"/\\\"}"
  s="${s//$'\n'/\\n}"
  printf '%s' "$s"
}

# Slack Incoming Webhook 알림. URL이 프로세스 목록(ps)에 보이지 않도록 curl 설정을 stdin으로 넘긴다.
notify() {
  local result="$1" message="$2"
  [[ -n "$SLACK_WEBHOOK_URL" ]] || return 0
  if [[ "$result" == "SUCCESS" && "$NOTIFY_ON_SUCCESS" != "true" ]]; then
    return 0
  fi
  if ! command -v curl >/dev/null 2>&1; then
    log WARN "curl이 없어 Slack 알림을 보내지 못했습니다"
    return 0
  fi

  local icon=":rotating_light:"
  [[ "$result" == "SUCCESS" ]] && icon=":white_check_mark:"
  local text payload
  text="$icon [MySQL 백업 $result] $(hostname) - $message"
  payload="{\"text\":\"$(json_escape "$text")\"}"

  if ! printf 'url = "%s"\n' "$SLACK_WEBHOOK_URL" \
      | curl -fsS -m 10 -K - -H 'Content-Type: application/json' --data "$payload" >/dev/null; then
    log WARN "Slack 알림 전송 실패"
  fi
}

human_bytes() {
  awk -v b="$1" 'BEGIN {
    split("B KB MB GB TB", u, " "); i = 1
    while (b >= 1024 && i < 5) { b /= 1024; i++ }
    printf (i == 1 ? "%d%s" : "%.1f%s"), b, u[i]
  }'
}

# 모니터링(Phase 2)에서 읽을 상태 파일. 실패해도 마지막 성공 시각은 유지한다.
write_status() {
  local result="$1" total="$2" ok="$3" failed="$4" failed_dbs="$5" bytes="$6"
  [[ -n "$STATUS_FILE" && -d "$(dirname "$STATUS_FILE")" ]] || return 0

  local now last_success=0
  now="$(date +%s)"
  if [[ -f "$STATUS_FILE" ]]; then
    last_success="$(sed -n 's/^last_success_epoch=//p' "$STATUS_FILE")"
    last_success="${last_success:-0}"
  fi
  [[ "$result" == "SUCCESS" ]] && last_success="$now"

  local tmp="$STATUS_FILE.tmp"
  {
    echo "last_run_time=$(date '+%F %T')"
    echo "last_run_epoch=$now"
    echo "last_result=$result"
    echo "last_success_epoch=$last_success"
    echo "db_total=$total"
    echo "db_success=$ok"
    echo "db_failed=$failed"
    echo "failed_dbs=$failed_dbs"
    echo "total_bytes=$bytes"
    echo "duration_seconds=$SECONDS"
  } > "$tmp" && mv -f "$tmp" "$STATUS_FILE"
}

die() {
  local message="$1" code="${2:-2}"
  log ERROR "$message"
  write_status "FAILURE" 0 0 0 "" 0
  notify "FAILURE" "$message"
  exit "$code"
}

cleanup() {
  if [[ -n "$CURRENT_TMP" && -e "$CURRENT_TMP" ]]; then
    rm -f -- "$CURRENT_TMP"
  fi
  if (( LOCK_ACQUIRED )); then
    rm -rf -- "$LOCK_DIR"
  fi
}

on_unexpected_error() {
  local line="$1" cmd="$2"
  log ERROR "예상치 못한 오류: ${line}번째 줄 '${cmd}'"
  write_status "FAILURE" 0 0 0 "" 0
  notify "FAILURE" "예상치 못한 오류 (line $line)"
}

trap cleanup EXIT
trap 'on_unexpected_error "$LINENO" "$BASH_COMMAND"' ERR
trap 'log WARN "중단 신호를 받아 종료합니다"; exit 130' INT TERM

# ---------------------------------------------------------------------------
# 준비 단계
# ---------------------------------------------------------------------------
parse_args() {
  while getopts ":c:h" opt; do
    case "$opt" in
      c) CONFIG_FILE="$OPTARG" ;;
      h) usage; exit 0 ;;
      :) echo "옵션 -$OPTARG 에 값이 필요합니다" >&2; exit 2 ;;
      *) echo "알 수 없는 옵션: -$OPTARG" >&2; usage >&2; exit 2 ;;
    esac
  done
}

load_config() {
  if [[ -f "$CONFIG_FILE" ]]; then
    # shellcheck source=/dev/null
    source "$CONFIG_FILE"
  else
    log WARN "설정 파일이 없어 기본값을 사용합니다: $CONFIG_FILE"
  fi

  LOG_FILE="${LOG_FILE:-$BACKUP_ROOT/logs/backup.log}"
  STATUS_FILE="${STATUS_FILE:-$BACKUP_ROOT/backup_status}"
  LOCK_DIR="$BACKUP_ROOT/.backup.lock"

  [[ "$BACKUP_ROOT" == /* ]] || die "BACKUP_ROOT는 절대 경로여야 합니다: $BACKUP_ROOT"

  local name
  for name in RETENTION_DAILY RETENTION_WEEKLY RETENTION_MONTHLY WEEKLY_DAY MONTHLY_DAY MIN_FREE_MB MIN_BACKUP_BYTES; do
    [[ "${!name}" =~ ^[0-9]+$ ]] || die "$name 값은 0 이상의 정수여야 합니다: ${!name}"
  done
  (( RETENTION_DAILY >= 1 )) || die "RETENTION_DAILY는 1 이상이어야 합니다"
  (( WEEKLY_DAY >= 1 && WEEKLY_DAY <= 7 )) || die "WEEKLY_DAY는 1~7이어야 합니다"
  (( MONTHLY_DAY >= 1 && MONTHLY_DAY <= 28 )) || die "MONTHLY_DAY는 1~28이어야 합니다"
}

prepare_dirs() {
  mkdir -p "$BACKUP_ROOT"/{daily,weekly,monthly} "$(dirname "$LOG_FILE")" \
    || die "백업 디렉토리를 만들 수 없습니다: $BACKUP_ROOT"
  chmod 700 "$BACKUP_ROOT" 2>/dev/null || true
  touch "$LOG_FILE" || die "로그 파일에 쓸 수 없습니다: $LOG_FILE"
  LOG_READY=1
}

# flock이 없는 환경에서도 동작하도록 mkdir의 원자성을 이용한 잠금
acquire_lock() {
  if mkdir "$LOCK_DIR" 2>/dev/null; then
    echo $$ > "$LOCK_DIR/pid"
    LOCK_ACQUIRED=1
    return 0
  fi

  local old_pid
  old_pid="$(cat "$LOCK_DIR/pid" 2>/dev/null || true)"
  if [[ -n "$old_pid" ]] && kill -0 "$old_pid" 2>/dev/null; then
    return 1
  fi

  log WARN "비정상 종료로 남은 잠금을 제거합니다 (pid=${old_pid:-unknown})"
  rm -rf -- "$LOCK_DIR"
  mkdir "$LOCK_DIR" 2>/dev/null || return 1
  echo $$ > "$LOCK_DIR/pid"
  LOCK_ACQUIRED=1
}

check_prereqs() {
  local cmd
  for cmd in mysqldump gzip sha256sum; do
    command -v "$cmd" >/dev/null 2>&1 || die "필수 명령어가 없습니다: $cmd"
  done
  if [[ "$DATABASES" == "all" ]]; then
    command -v mysql >/dev/null 2>&1 || die "DATABASES=all 은 mysql 클라이언트가 필요합니다"
  fi

  [[ -r "$MYSQL_DEFAULTS_FILE" ]] || die "MySQL 접속 정보 파일을 읽을 수 없습니다: $MYSQL_DEFAULTS_FILE"
  local perm
  perm="$(stat -c '%a' "$MYSQL_DEFAULTS_FILE" 2>/dev/null || echo '?')"
  if [[ "$perm" != "600" && "$perm" != "400" ]]; then
    log WARN "접속 정보 파일 권한이 $perm 입니다. chmod 600 을 권장합니다: $MYSQL_DEFAULTS_FILE"
  fi
}

check_disk_space() {
  local free_mb
  free_mb="$(df -Pm "$BACKUP_ROOT" | awk 'NR == 2 { print $4 }')"
  [[ "$free_mb" =~ ^[0-9]+$ ]] || die "디스크 여유 공간을 확인하지 못했습니다"
  if (( free_mb < MIN_FREE_MB )); then
    die "디스크 여유 공간 부족: ${free_mb}MB (최소 ${MIN_FREE_MB}MB 필요)"
  fi
  log INFO "디스크 여유 공간: ${free_mb}MB"
}

# 잠금을 잡은 상태이므로 남아 있는 .partial 파일은 이전 실행이 중간에 죽은 흔적이다
remove_stale_partials() {
  local f
  while IFS= read -r f; do
    log WARN "이전 실행이 남긴 미완성 파일 삭제: ${f#"$BACKUP_ROOT"/}"
    rm -f -- "$f"
  done < <(find "$BACKUP_ROOT/daily" -maxdepth 1 -type f -name '*.partial')
}

get_databases() {
  local dbs db ex skip
  if [[ "$DATABASES" == "all" ]]; then
    dbs="$(mysql --defaults-file="$MYSQL_DEFAULTS_FILE" -N -B -e 'SHOW DATABASES')" || return 1
  else
    dbs="$DATABASES"
  fi

  for db in $dbs; do
    skip=0
    for ex in $EXCLUDE_DATABASES; do
      if [[ "$db" == "$ex" ]]; then skip=1; break; fi
    done
    if (( ! skip )); then
      printf '%s\n' "$db"
    fi
  done
}

# ---------------------------------------------------------------------------
# 백업 단계
# 주의: 아래 함수들은 if 조건 안에서 호출되므로 set -e가 동작하지 않는다.
#       그래서 모든 단계를 직접 확인하고 실패하면 return 1 한다.
# ---------------------------------------------------------------------------
verify_backup() {
  local db="$1" file="$2"

  if ! gzip -t "$file" 2>/dev/null; then
    log ERROR "[$db] gzip 무결성 검사 실패"
    return 1
  fi

  local size
  size="$(wc -c < "$file" | tr -d ' ')"
  if (( size < MIN_BACKUP_BYTES )); then
    log ERROR "[$db] 백업 파일이 너무 작습니다: ${size}B (최소 ${MIN_BACKUP_BYTES}B)"
    return 1
  fi

  # mysqldump는 정상 종료 시 마지막 줄에 "-- Dump completed" 를 남긴다 (--skip-comments 사용 시 제외)
  if ! gzip -dc "$file" | tail -n 1 | grep -q -- '-- Dump completed'; then
    log ERROR "[$db] 덤프 완료 표시가 없습니다. 덤프가 중간에 끊겼을 수 있습니다"
    return 1
  fi
}

backup_database() {
  local db="$1"
  local name="${db}_${TIMESTAMP}.sql.gz"
  local final="$BACKUP_ROOT/daily/$name"
  local tmp="$final.partial"
  local err_file="$BACKUP_ROOT/logs/.mysqldump_${db}.err"
  local started=$SECONDS

  CURRENT_TMP="$tmp"
  log INFO "[$db] 덤프 시작"

  # shellcheck disable=SC2086  # MYSQLDUMP_OPTS는 여러 옵션을 공백으로 나눠 넘기기 위해 따옴표 없이 사용
  if ! mysqldump --defaults-file="$MYSQL_DEFAULTS_FILE" $MYSQLDUMP_OPTS --databases "$db" \
      2> "$err_file" | gzip -c > "$tmp"; then
    log ERROR "[$db] mysqldump 실패: $(tr '\n' ' ' < "$err_file")"
    rm -f -- "$tmp" "$err_file"
    CURRENT_TMP=""
    return 1
  fi
  if [[ -s "$err_file" ]]; then
    log WARN "[$db] mysqldump 경고: $(tr '\n' ' ' < "$err_file")"
  fi
  rm -f -- "$err_file"

  if ! verify_backup "$db" "$tmp"; then
    rm -f -- "$tmp"
    CURRENT_TMP=""
    return 1
  fi

  # 검증을 통과한 파일만 최종 이름으로 바꾼다. 같은 파일시스템 안의 mv는 원자적이다.
  mv -f -- "$tmp" "$final" || { log ERROR "[$db] 파일 이름 변경 실패"; return 1; }
  CURRENT_TMP=""

  # 체크섬은 파일 이름만 기록해서 해당 폴더에서 sha256sum -c 로 바로 검증할 수 있게 한다
  if ! (cd "$BACKUP_ROOT/daily" && sha256sum "$name" > "$name.sha256"); then
    log ERROR "[$db] 체크섬 생성 실패"
    rm -f -- "$final" "$final.sha256"
    return 1
  fi

  local size
  size="$(wc -c < "$final" | tr -d ' ')"
  TOTAL_BYTES=$(( TOTAL_BYTES + size ))
  log INFO "[$db] 완료: daily/$name ($(human_bytes "$size"), $(( SECONDS - started ))초)"
}

# 주간/월간 보관본은 하드 링크로 만든다. 일간본이 지워져도 남고, 디스크는 추가로 쓰지 않는다.
promote() {
  local db="$1" tier="$2"
  local name="${db}_${TIMESTAMP}.sql.gz"
  local src="$BACKUP_ROOT/daily/$name"
  local dst="$BACKUP_ROOT/$tier/$name"
  local f

  for f in "" ".sha256"; do
    ln -f -- "$src$f" "$dst$f" 2>/dev/null || cp -p -- "$src$f" "$dst$f" || {
      log ERROR "[$db] $tier 보관본 생성 실패"
      return 1
    }
  done
  log INFO "[$db] $tier 보관본 생성: $tier/$name"
}

# 날짜가 아니라 개수 기준으로 지운다.
# 백업이 며칠 동안 실패해도 "N일 지난 파일 삭제" 때문에 마지막 정상 백업까지 사라지는 일을 막는다.
apply_retention() {
  local db="$1" tier="$2" keep="$3"
  local pattern="${db}_[0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]_[0-9][0-9][0-9][0-9][0-9][0-9].sql.gz"
  local -a files
  local i

  mapfile -t files < <(find "$BACKUP_ROOT/$tier" -maxdepth 1 -type f -name "$pattern" | sort -r)
  for (( i = keep; i < ${#files[@]}; i++ )); do
    rm -f -- "${files[i]}" "${files[i]}.sha256"
    log INFO "[$db] 보관 개수 초과로 삭제: $tier/$(basename "${files[i]}")"
  done
}

# ---------------------------------------------------------------------------
# main
# ---------------------------------------------------------------------------
main() {
  parse_args "$@"
  load_config
  prepare_dirs
  if ! acquire_lock; then
    # 실행 중인 백업의 상태 파일을 덮어쓰지 않도록 die 대신 로그와 알림만 남긴다
    log ERROR "이미 다른 백업이 실행 중입니다 ($LOCK_DIR)"
    notify "FAILURE" "이전 백업이 아직 실행 중이라 이번 실행을 건너뜀"
    exit 3
  fi

  read -r TIMESTAMP DOW DOM < <(date '+%Y%m%d_%H%M%S %u %d')
  local is_weekly=0 is_monthly=0
  (( DOW == WEEKLY_DAY )) && is_weekly=1
  (( 10#$DOM == MONTHLY_DAY )) && is_monthly=1

  log INFO "===== 백업 시작 ($TIMESTAMP, 설정: $CONFIG_FILE) ====="
  check_prereqs
  check_disk_space
  remove_stale_partials

  local -a dbs
  local db_list
  db_list="$(get_databases)" || die "데이터베이스 목록을 가져오지 못했습니다 (접속 정보와 권한을 확인하세요)"
  mapfile -t dbs <<< "$db_list"
  if [[ -z "${dbs[0]:-}" ]]; then
    die "백업할 데이터베이스가 없습니다 (DATABASES / EXCLUDE_DATABASES 확인)"
  fi
  log INFO "대상 DB (${#dbs[@]}개): ${dbs[*]}"

  TOTAL_BYTES=0
  local db ok=0 failed=0
  local -a failed_dbs=()

  for db in "${dbs[@]}"; do
    if backup_database "$db"; then
      ok=$(( ok + 1 ))
      if (( is_weekly && RETENTION_WEEKLY > 0 )); then promote "$db" weekly || true; fi
      if (( is_monthly && RETENTION_MONTHLY > 0 )); then promote "$db" monthly || true; fi
      # 오늘 백업에 성공한 DB만 정리한다 (실패한 DB의 예전 백업은 남겨 둔다)
      apply_retention "$db" daily "$RETENTION_DAILY"
      apply_retention "$db" weekly "$RETENTION_WEEKLY"
      apply_retention "$db" monthly "$RETENTION_MONTHLY"
    else
      failed=$(( failed + 1 ))
      failed_dbs+=("$db")
    fi
  done

  local result="SUCCESS"
  if (( failed > 0 && ok > 0 )); then
    result="PARTIAL"
  elif (( failed > 0 )); then
    result="FAILURE"
  fi

  local summary
  summary="성공 ${ok}/${#dbs[@]}, 총 $(human_bytes "$TOTAL_BYTES"), ${SECONDS}초"
  (( failed > 0 )) && summary+=", 실패: ${failed_dbs[*]}"

  write_status "$result" "${#dbs[@]}" "$ok" "$failed" "${failed_dbs[*]:-}" "$TOTAL_BYTES"
  notify "$result" "$summary"

  if [[ "$result" == "SUCCESS" ]]; then
    log INFO "===== 백업 완료: $summary ====="
    exit 0
  fi
  log ERROR "===== 백업 실패($result): $summary ====="
  exit 1
}

main "$@"
