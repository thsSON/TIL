#!/usr/bin/env bash
#
# restore.sh - 장애 시 백업으로 DB 복구 (운영 DB를 백업 시점으로 되돌림)
#
# 사용법:
#   ./restore.sh -d DB [-f 백업파일] [-o] [-y] [-c 설정파일]
#     -d DB    복구할 DB 이름 (필수)
#     -f 파일  사용할 백업 파일 (생략하면 로컬의 가장 최근 백업)
#     -o       로컬 백업 대신 원격 백업 서버(restic)의 최신 스냅샷에서 가져옴 (로컬 디스크 유실 대비)
#     -y       확인 질문 없이 진행 (자동화·테스트용)
#
# 순서: 백업 파일 확보 → 체크섬·gzip·DB 이름 검증 → 확인(DB 이름 입력) → 현재 상태 안전 백업
#       → DROP 후 복원 → 테이블·행 수 검증 → 단계별 소요 시간 기록
#
# 종료 코드: 0 성공 / 1 복원 실패 / 2 설정·검증 오류 / 4 사용자가 취소

set -Eeuo pipefail
umask 077

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
readonly SCRIPT_DIR
CONFIG_FILE="${BACKUP_CONF:-$SCRIPT_DIR/backup.conf}"

BACKUP_ROOT="/var/backups/mysql"
MYSQLDUMP_OPTS="--single-transaction --quick --routines --triggers --events --hex-blob --no-tablespaces"
RESTORE_DEFAULTS_FILE="$HOME/.my-restore.cnf"   # DB를 만들고 지울 수 있는 관리자 계정
RESTIC_ENV_FILE="$HOME/.restic.env"
RESTIC_TAG="mysql"

DB=""
FILE=""
FROM_OFFSITE=0
ASSUME_YES=0
WORK=""
LOG_FILE=""
T_START=$SECONDS

log() {
  local line
  line="$(date '+%F %T') [$1] ${*:2}"
  if [[ "$1" == "INFO" ]]; then printf '%s\n' "$line"; else printf '%s\n' "$line" >&2; fi
  if [[ -n "$LOG_FILE" ]]; then printf '%s\n' "$line" >> "$LOG_FILE"; fi
}
die() { log ERROR "$1"; exit "${2:-2}"; }

cleanup() { if [[ -n "$WORK" ]]; then rm -rf -- "$WORK"; fi; }
trap cleanup EXIT

usage() { sed -n '3,11p' "$0" | sed 's/^# \{0,1\}//'; }

mysql_r() { mysql --defaults-file="$RESTORE_DEFAULTS_FILE" "$@"; }

parse_args() {
  while getopts ":d:f:oyc:h" opt; do
    case "$opt" in
      d) DB="$OPTARG" ;;
      f) FILE="$OPTARG" ;;
      o) FROM_OFFSITE=1 ;;
      y) ASSUME_YES=1 ;;
      c) CONFIG_FILE="$OPTARG" ;;
      h) usage; exit 0 ;;
      *) usage >&2; exit 2 ;;
    esac
  done
  [[ -n "$DB" ]] || { usage >&2; exit 2; }
  # SQL 식별자로 그대로 쓰므로 안전한 문자만 허용
  [[ "$DB" =~ ^[A-Za-z0-9_]+$ ]] || die "DB 이름에 허용되지 않는 문자가 있습니다: $DB"
  [[ -z "$FILE" || $FROM_OFFSITE -eq 0 ]] || die "-f 와 -o 는 함께 쓸 수 없습니다"
}

load_config() {
  # shellcheck source=/dev/null
  [[ -f "$CONFIG_FILE" ]] && source "$CONFIG_FILE"
  mkdir -p "$BACKUP_ROOT/logs" "$BACKUP_ROOT/pre_restore" 2>/dev/null || true
  [[ -w "$BACKUP_ROOT/logs" ]] && LOG_FILE="$BACKUP_ROOT/logs/restore.log"
  WORK="$(mktemp -d)"

  local cmd
  for cmd in mysql mysqldump gzip sha256sum; do
    command -v "$cmd" >/dev/null 2>&1 || die "필수 명령어가 없습니다: $cmd"
  done
  [[ -r "$RESTORE_DEFAULTS_FILE" ]] || die "복구용 접속 정보 파일을 읽을 수 없습니다: $RESTORE_DEFAULTS_FILE"
  mysql_r -N -e 'SELECT 1' >/dev/null 2>"$WORK/conn.err" \
    || die "복구 대상 MySQL에 접속할 수 없습니다: $(tr '\n' ' ' < "$WORK/conn.err")"
}

latest_local() {
  local d f
  for d in daily weekly monthly; do
    f="$(find "$BACKUP_ROOT/$d" -maxdepth 1 -type f -name "${DB}_[0-9]*_[0-9]*.sql.gz" 2>/dev/null | sort | tail -n 1)"
    if [[ -n "$f" ]]; then echo "$f"; return 0; fi
  done
  return 1
}

# 원격 저장소의 최신 스냅샷에서 이 DB의 가장 최근 백업과 체크섬 파일을 꺼낸다
fetch_offsite() {
  command -v restic >/dev/null 2>&1 || die "restic 이 설치되어 있지 않습니다"
  [[ -r "$RESTIC_ENV_FILE" ]] || die "restic 설정 파일을 읽을 수 없습니다: $RESTIC_ENV_FILE"
  set -a
  # shellcheck source=/dev/null
  source "$RESTIC_ENV_FILE"
  set +a

  local snap
  # 이 서버의 BACKUP_ROOT 를 백업한 스냅샷 중 가장 최근 것
  snap="$(restic snapshots --tag "$RESTIC_TAG" --path "$BACKUP_ROOT/daily" --path "$BACKUP_ROOT/monthly" \
            --path "$BACKUP_ROOT/weekly" --latest 1 --json 2>"$WORK/restic.err" \
          | grep -oE '"short_id":"[0-9a-f]+"' | tail -n 1 | cut -d'"' -f4)" || true
  [[ -n "$snap" ]] || die "원격 저장소에서 스냅샷을 찾지 못했습니다: $(tr '\n' ' ' < "$WORK/restic.err" | cut -c1-200)"

  local name
  name="$(restic ls "$snap" "$BACKUP_ROOT/daily" 2>/dev/null \
          | grep -E "/${DB}_[0-9]{8}_[0-9]{6}\.sql\.gz$" | sort | tail -n 1)" || true
  [[ -n "$name" ]] || die "스냅샷 $snap 에 $DB 백업이 없습니다"

  mkdir -p "$WORK/offsite"
  restic dump "$snap" "$name" > "$WORK/offsite/$(basename "$name")" \
    && restic dump "$snap" "$name.sha256" > "$WORK/offsite/$(basename "$name").sha256" \
    || die "원격 저장소에서 백업 파일을 가져오지 못했습니다"
  log INFO "원격 스냅샷 $snap 에서 가져옴: $(basename "$name")"
  FILE="$WORK/offsite/$(basename "$name")"
}

verify_file() {
  [[ -f "$FILE" ]] || die "백업 파일이 없습니다: $FILE"
  local name dir
  name="$(basename "$FILE")"; dir="$(dirname "$FILE")"
  if [[ -f "$FILE.sha256" ]]; then
    (cd "$dir" && sha256sum -c --quiet "$name.sha256" >/dev/null 2>&1) \
      || die "체크섬 불일치: 백업 파일이 손상되었거나 변조되었습니다 ($name)"
  else
    log WARN "체크섬 파일이 없어 체크섬 검사를 건너뜁니다"
  fi
  gzip -t "$FILE" 2>/dev/null || die "gzip 무결성 검사 실패 ($name)"
  # mysqldump --databases 로 만든 덤프는 CREATE DATABASE 문에 DB 이름이 들어 있다
  gzip -dc "$FILE" | grep -m 1 '^CREATE DATABASE' | grep -qF "\`$DB\`" \
    || die "백업 파일의 DB 이름이 복구 대상($DB)과 다릅니다 ($name)"
  BACKUP_TABLES="$(gzip -dc "$FILE" | grep -c '^CREATE TABLE' || true)"
}

confirm() {
  local target
  target="$(mysql_r -N -e 'SELECT CONCAT(@@hostname, " (MySQL ", @@version, ")")')"
  log INFO "복구 대상 서버: $target"
  log INFO "복구 대상 DB  : $DB (현재 내용은 백업 시점으로 덮어써집니다)"
  log INFO "사용할 백업   : $(basename "$FILE") ($( ((FROM_OFFSITE)) && echo 원격 || echo 로컬 ), 테이블 ${BACKUP_TABLES}개)"
  (( ASSUME_YES )) && return 0
  [[ -t 0 ]] || die "확인 질문에 답할 수 없는 환경입니다. 자동 실행은 -y 를 쓰세요" 4
  local answer
  read -r -p "계속하려면 DB 이름($DB)을 입력하세요: " answer
  [[ "$answer" == "$DB" ]] || { log WARN "입력이 일치하지 않아 복구를 취소했습니다"; exit 4; }
}

# 지금 상태를 먼저 남겨 둔다. 잘못된 백업으로 복구했거나, 장애 이후에 들어온 데이터를 살려야 할 때 필요
safety_dump() {
  local exists
  exists="$(mysql_r -N -e "SELECT COUNT(*) FROM information_schema.SCHEMATA WHERE SCHEMA_NAME = '$DB'")"
  if [[ "$exists" == "0" ]]; then
    log INFO "현재 $DB 가 존재하지 않아 안전 백업을 건너뜁니다"
    return 0
  fi
  local out
  out="$BACKUP_ROOT/pre_restore/${DB}_before_restore_$(date '+%Y%m%d_%H%M%S').sql.gz"
  # shellcheck disable=SC2086
  if ! mysqldump --defaults-file="$RESTORE_DEFAULTS_FILE" $MYSQLDUMP_OPTS --databases "$DB" 2>"$WORK/safety.err" \
      | gzip -c > "$out"; then
    rm -f -- "$out"
    die "복구 전 안전 백업에 실패해 중단합니다: $(tr '\n' ' ' < "$WORK/safety.err")" 1
  fi
  log INFO "복구 전 현재 상태 저장: pre_restore/$(basename "$out")"
}

do_restore() {
  mysql_r -e "DROP DATABASE IF EXISTS \`$DB\`" || die "기존 DB 삭제 실패" 1
  if ! gzip -dc "$FILE" | mysql_r 2>"$WORK/restore.err"; then
    log ERROR "복원 실패: $(tr '\n' ' ' < "$WORK/restore.err")"
    log ERROR "복구 전 상태는 $BACKUP_ROOT/pre_restore/ 에 있습니다"
    exit 1
  fi
}

verify_result() {
  local tables t counts=()
  tables="$(mysql_r -N -B -e "SELECT table_name FROM information_schema.tables
            WHERE table_schema = '$DB' AND table_type = 'BASE TABLE' ORDER BY table_name")"
  for t in $tables; do
    counts+=("$t=$(mysql_r -N -B -e "SELECT COUNT(*) FROM \`$DB\`.\`$t\`")")
  done
  if (( ${#counts[@]} != BACKUP_TABLES )); then
    die "복원된 테이블 수(${#counts[@]})가 백업(${BACKUP_TABLES})과 다릅니다" 1
  fi
  log INFO "검증 통과: 테이블 ${#counts[@]}개 (${counts[*]})"
}

main() {
  parse_args "$@"
  load_config
  log INFO "===== DB 복구 시작: $DB ====="

  local t0=$SECONDS
  if (( FROM_OFFSITE )); then fetch_offsite; elif [[ -z "$FILE" ]]; then
    FILE="$(latest_local)" || die "로컬에서 $DB 백업을 찾지 못했습니다. 원격 백업은 -o 로 시도하세요"
  fi
  verify_file
  local t_prepare=$(( SECONDS - t0 ))

  confirm
  local t1=$SECONDS
  safety_dump
  local t_safety=$(( SECONDS - t1 ))

  t1=$SECONDS
  do_restore
  local t_restore=$(( SECONDS - t1 ))

  t1=$SECONDS
  verify_result
  local t_verify=$(( SECONDS - t1 ))

  log INFO "소요 시간: 파일 확보·검증 ${t_prepare}초, 안전 백업 ${t_safety}초, 복원 ${t_restore}초, 검증 ${t_verify}초 (확인 대기 제외)"
  log INFO "===== DB 복구 완료: $DB (전체 $(( SECONDS - T_START ))초) ====="
}

main "$@"
