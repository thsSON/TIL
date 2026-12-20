#!/usr/bin/env bash
#
# test_offsite_restore.sh - offsite.sh(원격 백업)와 restore.sh(장애 복구) 검증
#
# 사용법:
#   docker compose up -d --wait
#   ./tests/test_offsite_restore.sh
#
# 실습 MySQL 에 테스트 전용 DB(drill_t)를 만들어서 삭제·복구를 반복합니다. shop/hr 은 건드리지 않습니다.
# 원격 스냅샷은 'test' 태그로 만들고, 끝나면 백업 서버 관리자 권한으로 지웁니다.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
BASE="$(cd "$SCRIPT_DIR/.." && pwd)"
WORK="$(mktemp -d)"
DB=drill_t
PASS=0
FAIL=0
OUT=""
RC=0
R=(mysql --defaults-file="$HOME/.my-restore.cnf" -N -B)

cleanup() {
  "${R[@]}" -e "DROP DATABASE IF EXISTS $DB" 2>/dev/null
  # 테스트 스냅샷은 백업 서버 관리자 권한으로만 지울 수 있다
  local ids
  ids="$(cd "$BASE" && docker compose --profile admin run --rm -T offsite-admin snapshots --tag test --json 2>/dev/null \
         | grep -oE '"short_id":"[0-9a-f]+"' | cut -d'"' -f4)"
  if [[ -n "$ids" ]]; then
    # shellcheck disable=SC2086
    (cd "$BASE" && docker compose --profile admin run --rm -T offsite-admin forget --prune $ids >/dev/null 2>&1)
  fi
  rm -rf -- "$WORK"
}
trap cleanup EXIT

check() {
  local desc="$1"; shift
  if "$@"; then
    echo "  ✅ $desc"; PASS=$((PASS + 1))
  else
    echo "  ❌ $desc (rc=$RC)"; printf '%s\n' "$OUT" | sed 's/^/     /'; FAIL=$((FAIL + 1))
  fi
}
run() { OUT="$("$@" 2>&1)"; RC=$?; }
rc_is() { [[ "$RC" == "$1" ]]; }
out_has() { grep -qF -- "$1" <<< "$OUT"; }
rows() { "${R[@]}" -e "SELECT COUNT(*) FROM $DB.items" 2>/dev/null || echo "none"; }

CONF="$WORK/backup.conf"
cat > "$CONF" <<EOF
BACKUP_ROOT="$WORK/backups"
MYSQL_DEFAULTS_FILE="$HOME/.my.cnf"
DATABASES="$DB"
MIN_FREE_MB=10
RETENTION_WEEKLY=0
RETENTION_MONTHLY=0
RESTIC_TAG="test"
EOF

echo "준비: 테스트 DB($DB) 생성 → 로컬 백업"
"${R[@]}" -e "DROP DATABASE IF EXISTS $DB; CREATE DATABASE $DB; CREATE TABLE $DB.items (id INT PRIMARY KEY, name VARCHAR(20));
  INSERT INTO $DB.items VALUES (1,'a'),(2,'b'),(3,'c'),(4,'d'),(5,'e');"
"$BASE/backup.sh" -c "$CONF" >/dev/null 2>&1 || { echo "백업 실패"; exit 1; }

set -a; source "$HOME/.restic.env"; set +a

echo "[1] 원격 백업 전송"
run "$BASE/offsite.sh" -c "$CONF"
check "종료 코드 0, 스냅샷 생성, 저장소 검사 통과" bash -c '[[ $0 == 0 ]] && grep -q "저장소 검사 통과" <<< "$1"' "$RC" "$OUT"
check "offsite_status last_result=SUCCESS" grep -q '^last_result=SUCCESS' "$WORK/backups/offsite_status"

echo "[2] 암호화: 비밀번호 없이는 저장소를 읽을 수 없음"
run env RESTIC_PASSWORD=wrong-password RESTIC_PASSWORD_FILE= restic snapshots
check "잘못된 비밀번호로 접근 거부" bash -c '[[ $0 != 0 ]] && grep -qi "wrong password" <<< "$1"' "$RC" "$OUT"

echo "[3] append-only: 운영 서버(클라이언트)는 원격 백업을 지울 수 없음"
SNAP="$(restic snapshots --tag test --json | grep -oE '"short_id":"[0-9a-f]+"' | tail -n 1 | cut -d'"' -f4)"
run restic forget "$SNAP"
# 주의: restic 0.18 은 삭제가 거부돼도 종료 코드 0 을 돌려주므로, 서버 응답(403)으로 판정한다
check "백업 서버가 삭제 요청을 403으로 거부" out_has "403 Forbidden"
check "스냅샷이 그대로 남아 있음" bash -c "restic snapshots --tag test --json | grep -q '\"short_id\":\"$SNAP\"'"

echo "[4] 원격 저장소 접속 불가 → 실패 감지"
sed 's#127.0.0.1:[0-9]*#127.0.0.1:8999#' "$HOME/.restic.env" > "$WORK/bad.env"; chmod 600 "$WORK/bad.env"
cp "$CONF" "$WORK/bad.conf"; printf 'RESTIC_ENV_FILE="%s"\nRESTIC_TIMEOUT=15\n' "$WORK/bad.env" >> "$WORK/bad.conf"
started=$SECONDS
run "$BASE/offsite.sh" -c "$WORK/bad.conf"
check "종료 코드 1, 접속 불가 로그" bash -c '[[ $0 == 1 ]] && grep -qF "원격 저장소에 접속할 수 없습니다" <<< "$1"' "$RC" "$OUT"
check "제한 시간 안에 실패 판정 ($(( SECONDS - started ))초)" test $(( SECONDS - started )) -le 20
check "offsite_status FAILURE, 마지막 성공 시각 유지" bash -c "grep -q '^last_result=FAILURE' '$WORK/backups/offsite_status' && ! grep -q '^last_success_epoch=0' '$WORK/backups/offsite_status'"

echo "[5] 장애 복구: DB 삭제 → restore.sh (로컬 백업)"
"${R[@]}" -e "DROP DATABASE $DB"
run "$BASE/restore.sh" -c "$CONF" -d "$DB" -y
check "종료 코드 0, 행 수 5 복구" bash -c '[[ $0 == 0 && $1 == 5 ]]' "$RC" "$(rows)"
check "DB가 없던 상태라 안전 백업은 건너뜀" out_has "안전 백업을 건너뜁니다"

echo "[6] 복구 전 현재 상태 안전 백업"
"${R[@]}" -e "INSERT INTO $DB.items VALUES (6,'after-backup')"
run "$BASE/restore.sh" -c "$CONF" -d "$DB" -y
PRE="$(find "$WORK/backups/pre_restore" -name "${DB}_before_restore_*.sql.gz" | head -n 1)"
check "백업 시점(5행)으로 복구" bash -c '[[ $0 == 0 && $1 == 5 ]]' "$RC" "$(rows)"
check "복구 직전 상태(6번 행 포함)가 pre_restore에 저장됨" bash -c "[[ -n '$PRE' ]] && zcat '$PRE' | grep -q after-backup"

echo "[7] 로컬 백업 디스크 유실 → 원격 백업에서 복구 (restore.sh -o)"
"${R[@]}" -e "DROP DATABASE $DB"
rm -f "$WORK"/backups/daily/*
run "$BASE/restore.sh" -c "$CONF" -d "$DB" -o -y
check "종료 코드 0, 원격 스냅샷에서 5행 복구" bash -c '[[ $0 == 0 && $1 == 5 ]] && grep -q "원격 스냅샷" <<< "$2"' "$RC" "$(rows)" "$OUT"

echo "[8] 손상된 백업으로는 복구하지 않음 (DB를 건드리지 않음)"
"$BASE/backup.sh" -c "$CONF" >/dev/null 2>&1
GOOD="$(find "$WORK/backups/daily" -name "${DB}_*.sql.gz" | sort | tail -n 1)"
printf 'x' >> "$GOOD"
"${R[@]}" -e "INSERT INTO $DB.items VALUES (7,'keep-me')"
run "$BASE/restore.sh" -c "$CONF" -d "$DB" -f "$GOOD" -y
check "종료 코드 2, 체크섬 불일치" bash -c '[[ $0 == 2 ]] && grep -qF "체크섬 불일치" <<< "$1"' "$RC" "$OUT"
check "기존 DB 유지 (6행)" test "$(rows)" = 6

echo "[9] 다른 DB의 백업 파일로는 복구하지 않음"
SHOP="$(find /var/backups/mysql/daily -name 'shop_*.sql.gz' | sort | tail -n 1)"
run "$BASE/restore.sh" -c "$CONF" -d "$DB" -f "$SHOP" -y
check "종료 코드 2, DB 이름 불일치" bash -c '[[ $0 == 2 ]] && grep -qF "DB 이름이 복구 대상" <<< "$1"' "$RC" "$OUT"

echo "[10] 확인 질문: 이름을 잘못 입력하면 취소"
"$BASE/backup.sh" -c "$CONF" >/dev/null 2>&1
LATEST="$(find "$WORK/backups/daily" -name "${DB}_*.sql.gz" | sort | tail -n 1)"
run script -qec "$BASE/restore.sh -c $CONF -d $DB -f $LATEST" /dev/null <<< "wrong_name"
check "종료 코드 4, 취소 로그" bash -c '[[ $0 == 4 ]] && grep -qF "복구를 취소했습니다" <<< "$1"' "$RC" "$OUT"
check "DB 변경 없음 (6행)" test "$(rows)" = 6
run "$BASE/restore.sh" -c "$CONF" -d "$DB" -f "$LATEST" < /dev/null
check "터미널이 아니고 -y 도 없으면 거부 (종료 코드 4)" rc_is 4

echo
echo "결과: 통과 $PASS / 실패 $FAIL"
(( FAIL == 0 ))
