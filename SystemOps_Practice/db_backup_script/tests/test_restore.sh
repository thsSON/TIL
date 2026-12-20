#!/usr/bin/env bash
#
# test_restore.sh - restore_test.sh 가 정상 백업은 통과시키고, 문제 있는 백업은 걸러내는지 검증
#
# 사용법:
#   docker compose up -d --wait
#   ./tests/test_restore.sh
#
# 실제 백업 하나를 임시 폴더에 만든 뒤, 일부러 손상시킨 사본으로 restore_test.sh 를 실행합니다.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
BASE="$SCRIPT_DIR/.."
WORK="$(mktemp -d)"
trap 'rm -rf -- "$WORK"' EXIT
PASS=0
FAIL=0
OUT=""
RC=0

cat > "$WORK/backup.conf" <<EOF
BACKUP_ROOT="$WORK/backups"
MYSQL_DEFAULTS_FILE="$HOME/.my.cnf"
DATABASES="shop"
MIN_FREE_MB=10
RETENTION_WEEKLY=0
RETENTION_MONTHLY=0
EOF

run_restore_test() {
  OUT="$("$BASE/restore_test.sh" -c "$WORK/backup.conf" "$@" 2>&1)"
  RC=$?
}

check() {
  local desc="$1" expect_rc="$2" expect_text="$3"
  if [[ "$RC" == "$expect_rc" ]] && grep -qF -- "$expect_text" <<< "$OUT"; then
    echo "  ✅ $desc"
    PASS=$((PASS + 1))
  else
    echo "  ❌ $desc (기대: rc=$expect_rc, '$expect_text')"
    printf '%s\n' "$OUT" | sed 's/^/     /'
    FAIL=$((FAIL + 1))
  fi
}

# 같은 폴더에 사본을 만들고 체크섬도 새로 만든다 (체크섬은 맞지만 내용이 잘못된 경우를 만들기 위해)
make_variant() {
  local name="$1" sql="$2"
  local f="$WORK/backups/daily/${name}_20000101_000000.sql.gz"
  printf '%s\n' "$sql" | gzip -c > "$f"
  (cd "$WORK/backups/daily" && sha256sum "$(basename "$f")" > "$(basename "$f").sha256")
  echo "$f"
}

echo "준비: 테스트용 shop 백업 생성"
"$BASE/backup.sh" -c "$WORK/backup.conf" >/dev/null 2>&1 || { echo "백업 생성 실패"; exit 1; }
GOOD="$(find "$WORK/backups/daily" -name 'shop_*.sql.gz' | head -n 1)"

echo "[1] 정상 백업은 통과"
run_restore_test -f "$GOOD"
check "복원, 재덤프 비교, 행 수 리포트" 0 "customers=3, orders=4"

echo "[2] 백업 파일 변조 (체크섬 불일치)"
TAMPERED="$WORK/backups/daily/shop_19990101_000000.sql.gz"
cp "$GOOD" "$TAMPERED"
(cd "$WORK/backups/daily" && sha256sum "$(basename "$GOOD")" | sed "s/$(basename "$GOOD")/$(basename "$TAMPERED")/" > "$(basename "$TAMPERED").sha256")
printf 'x' >> "$TAMPERED"
run_restore_test -f "$TAMPERED"
check "체크섬 불일치로 실패" 1 "체크섬 불일치"

echo "[3] gzip 손상 (체크섬은 일치)"
BROKEN="$WORK/backups/daily/broken_20000101_000000.sql.gz"
head -c 200 "$GOOD" > "$BROKEN"
(cd "$WORK/backups/daily" && sha256sum "$(basename "$BROKEN")" > "$(basename "$BROKEN").sha256")
run_restore_test -f "$BROKEN"
check "gzip 검사에서 실패" 1 "gzip 무결성 검사 실패"

echo "[4] SQL 오류가 있는 백업 (체크섬·gzip은 정상)"
f="$(make_variant badsql "CREATE DATABASE badsql; USE badsql; CREATE TABLE t (id INT); INSERT INTO t VALUES (1,,2);")"
run_restore_test -f "$f"
check "복원 단계에서 실패" 1 "복원 실패"

echo "[5] 복원은 되지만 데이터가 조용히 바뀌는 백업"
# 덤프 헤더는 엄격 모드를 끄므로(SQL_MODE='NO_AUTO_VALUE_ON_ZERO'), DECIMAL(10,2)에 소수 셋째 자리를 넣으면
# 오류 없이 반올림되어 들어간다. 재덤프 비교가 이런 '조용한 데이터 변형'을 잡아내는지 확인한다.
f="$WORK/backups/daily/shop_19980101_000000.sql.gz"
gzip -dc "$GOOD" | sed 's/15000\.00/15000.999/' | gzip -c > "$f"
(cd "$WORK/backups/daily" && sha256sum "$(basename "$f")" > "$(basename "$f").sha256")
run_restore_test -f "$f"
check "재덤프 비교에서 차이 감지" 1 "원본 백업과 다릅니다"

echo "[6] 테이블 정의가 없는 백업"
f="$(make_variant nodata "CREATE DATABASE IF NOT EXISTS nodata;")"
run_restore_test -f "$f"
check "빈 백업으로 판정" 1 "CREATE TABLE"

echo "[7] 존재하지 않는 파일"
run_restore_test -f "$WORK/nope.sql.gz"
check "파일 없음으로 실패" 1 "파일이 없습니다"

echo "[8] 상태 파일 기록 (모니터링 연동용)"
run_restore_test -f "$GOOD"
RC=0; OUT="$(cat "$WORK/backups/restore_status")"
check "last_result=SUCCESS, last_success_epoch 기록" 0 "last_result=SUCCESS"
RC=0; OUT="$(grep -c "^last_success_epoch=[1-9]" "$WORK/backups/restore_status")"
check "last_success_epoch 가 0이 아님" 0 "1"

echo
echo "결과: 통과 $PASS / 실패 $FAIL"
echo "남은 임시 컨테이너: $(docker ps -aq --filter name=restore-test | wc -l)개"
(( FAIL == 0 ))
