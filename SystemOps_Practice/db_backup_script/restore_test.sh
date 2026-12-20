#!/usr/bin/env bash
#
# restore_test.sh - 백업 파일 복원 테스트 (임시 MySQL 컨테이너에 복원 후 검증)
#
# 사용법:
#   ./restore_test.sh [-c 설정파일] [-f 백업파일]... [-h]
#   -f 를 주지 않으면 daily/ 에서 DB별 가장 최근 백업을 검사합니다.
#
# 검증 단계:
#   1) sha256 체크섬 대조   2) gzip 무결성
#   3) 임시 컨테이너에 복원 (오류 없이 끝나야 함)
#   4) 복원된 DB를 같은 옵션으로 다시 덤프해 원본 백업과 비교 (주석 줄 제외, 완전히 같아야 통과)
#   5) 테이블별 행 수 리포트
#
# 종료 코드: 0 모두 통과 / 1 하나 이상 실패 / 2 설정·환경 오류

set -Eeuo pipefail
umask 077

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
readonly SCRIPT_DIR
CONFIG_FILE="${BACKUP_CONF:-$SCRIPT_DIR/backup.conf}"

# 기본값 (backup.conf 에서 덮어씀. 덤프 옵션은 backup.sh 와 같아야 비교가 성립함)
BACKUP_ROOT="/var/backups/mysql"
MYSQLDUMP_OPTS="--single-transaction --quick --routines --triggers --events --hex-blob --no-tablespaces"
SLACK_WEBHOOK_URL=""
RESTORE_IMAGE="mysql:8.0"      # 운영 서버와 같은 버전으로 맞춘다
RESTORE_TIMEOUT=120            # 임시 MySQL 기동 대기 시간(초)

CONTAINER=""
WORK=""
LOG_FILE=""
STATUS_FILE=""
declare -a FILES=()

log() {
  local line
  line="$(date '+%F %T') [$1] ${*:2}"
  printf '%s\n' "$line"
  if [[ -n "$LOG_FILE" ]]; then printf '%s\n' "$line" >> "$LOG_FILE"; fi
}

notify() {
  [[ -n "$SLACK_WEBHOOK_URL" ]] || return 0
  local text="${1//\"/\\\"}"
  printf 'url = "%s"\n' "$SLACK_WEBHOOK_URL" \
    | curl -fsS -m 10 -K - -H 'Content-Type: application/json' \
        --data "{\"text\":\":rotating_light: [MySQL 복원 테스트 실패] $(hostname) - $text\"}" >/dev/null \
    || log WARN "Slack 알림 전송 실패"
}

die() { log ERROR "$1"; notify "$1"; exit 2; }

cleanup() {
  if [[ -n "$CONTAINER" ]]; then docker rm -f "$CONTAINER" >/dev/null 2>&1 || true; fi
  if [[ -n "$WORK" ]]; then rm -rf -- "$WORK"; fi
}
trap cleanup EXIT
trap 'exit 130' INT TERM

usage() { sed -n '3,6p' "$0" | sed 's/^# \{0,1\}//'; }

parse_args() {
  while getopts ":c:f:h" opt; do
    case "$opt" in
      c) CONFIG_FILE="$OPTARG" ;;
      f) FILES+=("$OPTARG") ;;
      h) usage; exit 0 ;;
      *) usage >&2; exit 2 ;;
    esac
  done
}

load_config() {
  # shellcheck source=/dev/null
  [[ -f "$CONFIG_FILE" ]] && source "$CONFIG_FILE"
  mkdir -p "$BACKUP_ROOT/logs" 2>/dev/null || true
  if [[ -w "$BACKUP_ROOT/logs" ]]; then
    LOG_FILE="$BACKUP_ROOT/logs/restore_test.log"
    STATUS_FILE="$BACKUP_ROOT/restore_status"
  fi
  local cmd
  for cmd in docker mysql mysqldump gzip sha256sum diff; do
    command -v "$cmd" >/dev/null 2>&1 || die "필수 명령어가 없습니다: $cmd"
  done
  docker info >/dev/null 2>&1 || die "Docker 데몬에 접속할 수 없습니다"
}

# DB별 가장 최근 일간 백업 찾기 (파일명: DB_YYYYMMDD_HHMMSS.sql.gz)
find_latest_backups() {
  local f db
  declare -A latest=()
  while IFS= read -r f; do
    db="$(basename "$f")"; db="${db%_*_*.sql.gz}"
    latest[$db]="$f"   # 정렬된 순서로 읽으므로 마지막 값이 가장 최근
  done < <(find "$BACKUP_ROOT/daily" -maxdepth 1 -type f -name '*_[0-9]*_[0-9]*.sql.gz' | sort)
  for db in "${!latest[@]}"; do FILES+=("${latest[$db]}"); done
  (( ${#FILES[@]} > 0 )) || die "검사할 백업 파일이 없습니다: $BACKUP_ROOT/daily"
}

start_sandbox() {
  WORK="$(mktemp -d)"
  local pw port i
  pw="$(head -c 18 /dev/urandom | base64 | tr -dc 'A-Za-z0-9')"
  CONTAINER="restore-test-$$"

  # 포트는 127.0.0.1 의 빈 포트에 임의로 연결 (외부 노출 없음)
  docker run -d --name "$CONTAINER" -e MYSQL_ROOT_PASSWORD="$pw" \
    -p 127.0.0.1::3306 "$RESTORE_IMAGE" >/dev/null || die "임시 MySQL 컨테이너를 시작하지 못했습니다"
  port="$(docker port "$CONTAINER" 3306/tcp | head -n 1 | awk -F: '{print $NF}')"

  printf '[client]\nuser=root\npassword=%s\nhost=127.0.0.1\nport=%s\n' "$pw" "$port" > "$WORK/sandbox.cnf"

  # 초기화 중에는 TCP 접속을 받지 않으므로, TCP로 접속되면 준비 완료로 판단
  for (( i = 0; i < RESTORE_TIMEOUT; i++ )); do
    if mysql --defaults-file="$WORK/sandbox.cnf" -N -e 'SELECT 1' >/dev/null 2>&1; then
      log INFO "임시 MySQL 준비 완료 ($RESTORE_IMAGE, 127.0.0.1:$port, ${i}초)"
      return 0
    fi
    sleep 1
  done
  die "임시 MySQL이 ${RESTORE_TIMEOUT}초 안에 준비되지 않았습니다"
}

# 주석 줄(덤프 시각, 서버 버전 등)은 실행할 때마다 달라지므로 비교에서 제외
normalize() { grep -v '^-- ' || true; }

test_one() {
  local file="$1" name db started=$SECONDS
  name="$(basename "$file")"
  db="${name%_*_*.sql.gz}"
  log INFO "[$db] 검사 시작: $name"

  if [[ -f "$file.sha256" ]]; then
    if ! (cd "$(dirname "$file")" && sha256sum -c --quiet "$name.sha256" >/dev/null 2>&1); then
      log ERROR "[$db] 체크섬 불일치: 백업 파일이 손상되었거나 변조되었습니다"
      return 1
    fi
  else
    log WARN "[$db] 체크섬 파일이 없어 체크섬 검사를 건너뜁니다"
  fi

  if ! gzip -t "$file" 2>/dev/null; then
    log ERROR "[$db] gzip 무결성 검사 실패"
    return 1
  fi

  # 같은 이름의 DB가 이전 검사에서 남아 있지 않도록 먼저 지운다 (임시 컨테이너 안에서만)
  mysql --defaults-file="$WORK/sandbox.cnf" -e "DROP DATABASE IF EXISTS \`$db\`"
  local restore_started=$SECONDS
  if ! gzip -dc "$file" | mysql --defaults-file="$WORK/sandbox.cnf" 2> "$WORK/restore.err"; then
    log ERROR "[$db] 복원 실패: $(tr '\n' ' ' < "$WORK/restore.err")"
    return 1
  fi
  local restore_sec=$(( SECONDS - restore_started ))

  # shellcheck disable=SC2086
  if ! mysqldump --defaults-file="$WORK/sandbox.cnf" $MYSQLDUMP_OPTS --databases "$db" 2>/dev/null \
      | normalize > "$WORK/redump.sql"; then
    log ERROR "[$db] 복원된 DB를 다시 덤프하지 못했습니다"
    return 1
  fi
  gzip -dc "$file" | normalize > "$WORK/original.sql"
  if ! grep -q '^CREATE TABLE' "$WORK/original.sql"; then
    log ERROR "[$db] 백업에 테이블 정의(CREATE TABLE)가 없습니다"
    return 1
  fi
  if ! diff -q "$WORK/original.sql" "$WORK/redump.sql" >/dev/null; then
    log ERROR "[$db] 복원 결과가 원본 백업과 다릅니다 (차이 일부):"
    diff "$WORK/original.sql" "$WORK/redump.sql" | head -n 10 | while IFS= read -r l; do log ERROR "    $l"; done
    return 1
  fi

  # 테이블별 행 수 리포트 (information_schema.table_rows 는 추정치라서 COUNT(*)로 직접 센다)
  local t report counts=() tables
  tables="$(mysql --defaults-file="$WORK/sandbox.cnf" -N -B -e "
    SELECT table_name FROM information_schema.tables
    WHERE table_schema = '$db' AND table_type = 'BASE TABLE' ORDER BY table_name")"
  for t in $tables; do
    counts+=("$t=$(mysql --defaults-file="$WORK/sandbox.cnf" -N -B -e "SELECT COUNT(*) FROM \`$db\`.\`$t\`")")
  done
  report="${counts[*]:-테이블 없음}"

  log INFO "[$db] 통과: 테이블 ${#counts[@]}개 (${report// /, }), 복원 ${restore_sec}초, 전체 $(( SECONDS - started ))초"
}

# 키 이름은 backup_status / offsite_status 와 같게 맞춘다 (모니터링에서 같은 방식으로 읽기 위해)
# 실패해도 마지막 성공 시각은 유지한다
write_status() {
  [[ -n "$STATUS_FILE" ]] || return 0
  local now last_success=0
  now="$(date +%s)"
  if [[ -f "$STATUS_FILE" ]]; then
    last_success="$(sed -n 's/^last_success_epoch=//p' "$STATUS_FILE")"; last_success="${last_success:-0}"
  fi
  [[ "$1" == "SUCCESS" ]] && last_success="$now"
  {
    echo "last_run_time=$(date '+%F %T')"
    echo "last_run_epoch=$now"
    echo "last_result=$1"
    echo "last_success_epoch=$last_success"
    echo "files_tested=$2"
    echo "files_failed=$3"
    echo "duration_seconds=$SECONDS"
  } > "$STATUS_FILE.tmp" && mv -f "$STATUS_FILE.tmp" "$STATUS_FILE"
}

main() {
  parse_args "$@"
  load_config
  (( ${#FILES[@]} > 0 )) || find_latest_backups

  log INFO "===== 복원 테스트 시작 (대상 ${#FILES[@]}개) ====="
  start_sandbox

  local f ok=0 failed=0
  local -a failed_names=()
  for f in "${FILES[@]}"; do
    if [[ ! -f "$f" ]]; then
      log ERROR "파일이 없습니다: $f"; failed=$((failed + 1)); failed_names+=("$(basename "$f")"); continue
    fi
    if test_one "$f"; then ok=$((ok + 1)); else failed=$((failed + 1)); failed_names+=("$(basename "$f")"); fi
  done

  if (( failed == 0 )); then
    write_status SUCCESS "${#FILES[@]}" 0
    log INFO "===== 복원 테스트 통과: ${ok}/${#FILES[@]}, ${SECONDS}초 ====="
    exit 0
  fi
  write_status FAILURE "${#FILES[@]}" "$failed"
  log ERROR "===== 복원 테스트 실패: ${failed}/${#FILES[@]} (${failed_names[*]}) ====="
  notify "실패 ${failed}/${#FILES[@]}: ${failed_names[*]}"
  exit 1
}

main "$@"
