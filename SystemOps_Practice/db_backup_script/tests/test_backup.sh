#!/usr/bin/env bash
#
# test_backup.sh - backup.sh 동작 검증 (정상 + 장애 시나리오)
#
# 사용법:
#   docker compose up -d --wait     # 실습용 MySQL 먼저 실행
#   ./tests/test_backup.sh
#
# 전제: ~/.my.cnf 에 백업 계정 접속 정보가 있고, mysqldump / mysql / python3 가 설치되어 있음
# 각 테스트는 임시 디렉토리를 BACKUP_ROOT로 쓰므로 실제 백업(/var/backups/mysql)에는 영향이 없습니다.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
BACKUP_SH="$SCRIPT_DIR/../backup.sh"
WORK="$(mktemp -d)"
PASS=0
FAIL=0
OUT=""
RC=0

cleanup() {
  [[ -n "${WEBHOOK_PID:-}" ]] && kill "$WEBHOOK_PID" 2>/dev/null
  [[ -n "${SLEEP_PID:-}" ]] && kill "$SLEEP_PID" 2>/dev/null
  rm -rf -- "$WORK"
}
trap cleanup EXIT

# 테스트마다 독립된 설정 파일과 백업 디렉토리를 만든다
# 사용: make_conf 이름 [추가 설정 줄...]  → 설정 파일 경로 출력
make_conf() {
  local name="$1"; shift
  local root="$WORK/$name"
  mkdir -p "$root"
  {
    echo "BACKUP_ROOT=\"$root/backups\""
    echo "MYSQL_DEFAULTS_FILE=\"$HOME/.my.cnf\""
    echo "MIN_FREE_MB=10"
    echo "RETENTION_WEEKLY=0"
    echo "RETENTION_MONTHLY=0"
    printf '%s\n' "$@"
  } > "$root/backup.conf"
  echo "$root/backup.conf"
}

run_backup() {
  OUT="$("$BACKUP_SH" -c "$1" 2>&1)"
  RC=$?
}

root_of() { sed -n 's/^BACKUP_ROOT="\(.*\)"$/\1/p' "$1"; }
status_of() { sed -n "s/^$2=//p" "$(root_of "$1")/backup_status"; }
count_files() { find "$(root_of "$1")/$2" -maxdepth 1 -name "${3}_*.sql.gz" 2>/dev/null | wc -l; }

check() {
  local desc="$1"; shift
  if "$@"; then
    echo "  ✅ $desc"
    PASS=$((PASS + 1))
  else
    echo "  ❌ $desc"
    echo "     --- backup.sh 출력 (rc=$RC) ---"
    printf '%s\n' "$OUT" | sed 's/^/     /'
    FAIL=$((FAIL + 1))
  fi
}

rc_is() { [[ "$RC" == "$1" ]]; }
out_has() { grep -qF -- "$1" <<< "$OUT"; }

# ---------------------------------------------------------------------------
echo "[1] 정상 백업"
c="$(make_conf t1)"
run_backup "$c"
check "종료 코드 0" rc_is 0
check "shop, hr 백업 파일 생성" test "$(count_files "$c" daily shop)" -eq 1 -a "$(count_files "$c" daily hr)" -eq 1
check "sha256 체크섬 검증 통과" bash -c "cd '$(root_of "$c")/daily' && sha256sum -c --quiet *.sha256"
check "상태 파일 last_result=SUCCESS" test "$(status_of "$c" last_result)" = SUCCESS
check "덤프에 프로시저 포함 (--routines)" bash -c "zcat '$(root_of "$c")'/daily/shop_*.sql.gz | grep -q 'PROCEDURE \`customer_total\`'"

echo "[2] 보관 정책: 일간 3개만 유지"
c="$(make_conf t2 "RETENTION_DAILY=3")"
for _ in 1 2 3 4 5; do run_backup "$c"; sleep 1; done
check "5번 실행 후 DB별 3개만 남음" test "$(count_files "$c" daily shop)" -eq 3 -a "$(count_files "$c" daily hr)" -eq 3
check "체크섬 파일도 함께 삭제됨" test "$(find "$(root_of "$c")/daily" -name '*.sha256' | wc -l)" -eq 6

echo "[3] 일부 DB 실패 → PARTIAL"
c="$(make_conf t3 'DATABASES="shop no_such_db"')"
run_backup "$c"
check "종료 코드 1" rc_is 1
check "상태 파일 last_result=PARTIAL, failed_dbs=no_such_db" test "$(status_of "$c" last_result)/$(status_of "$c" failed_dbs)" = "PARTIAL/no_such_db"
check "성공한 DB(shop)는 백업됨" test "$(count_files "$c" daily shop)" -eq 1

echo "[4] 접속 정보 오류 → 실패, 마지막 성공 시각 유지"
c="$(make_conf t4)"
run_backup "$c"
last_ok="$(status_of "$c" last_success_epoch)"
sed 's/^password=.*/password=wrong_password/' "$HOME/.my.cnf" > "$WORK/bad.cnf"; chmod 600 "$WORK/bad.cnf"
echo "MYSQL_DEFAULTS_FILE=\"$WORK/bad.cnf\"" >> "$c"
sleep 1
run_backup "$c"
check "종료 코드 2" rc_is 2
check "상태 파일 last_result=FAILURE" test "$(status_of "$c" last_result)" = FAILURE
check "last_success_epoch는 이전 성공 시각 유지" test "$(status_of "$c" last_success_epoch)" = "$last_ok"

echo "[5] DB 서버 접속 불가 (포트에 서버 없음)"
sed 's/^port=.*/port=3399/' "$HOME/.my.cnf" > "$WORK/down.cnf"; chmod 600 "$WORK/down.cnf"
c="$(make_conf t5 "MYSQL_DEFAULTS_FILE=\"$WORK/down.cnf\"")"
run_backup "$c"
check "종료 코드 2, 목록 조회 실패 로그" bash -c '[[ $0 == 2 ]] && grep -qF "데이터베이스 목록을 가져오지 못했습니다" <<< "$1"' "$RC" "$OUT"

echo "[6] 디스크 여유 공간 부족"
c="$(make_conf t6 "MIN_FREE_MB=999999999")"
run_backup "$c"
check "종료 코드 2, 공간 부족 로그" bash -c '[[ $0 == 2 ]] && grep -qF "디스크 여유 공간 부족" <<< "$1"' "$RC" "$OUT"
check "백업 파일을 만들지 않음" test "$(count_files "$c" daily shop)" -eq 0

echo "[7] 덤프가 불완전하면 버림 (완료 표시 없음)"
c="$(make_conf t7 'MYSQLDUMP_OPTS="--single-transaction --no-tablespaces --skip-comments"')"
run_backup "$c"
check "종료 코드 1, 완료 표시 없음 로그" bash -c '[[ $0 == 1 ]] && grep -qF "덤프 완료 표시가 없습니다" <<< "$1"' "$RC" "$OUT"
check "검증 실패한 파일과 .partial이 남지 않음" test "$(find "$(root_of "$c")/daily" -type f | wc -l)" -eq 0

echo "[8] 중복 실행 방지 잠금"
c="$(make_conf t8)"
mkdir -p "$(root_of "$c")/.backup.lock"
sleep 300 & SLEEP_PID=$!
echo "$SLEEP_PID" > "$(root_of "$c")/.backup.lock/pid"
run_backup "$c"
check "실행 중인 잠금이 있으면 종료 코드 3" rc_is 3
kill "$SLEEP_PID"; wait "$SLEEP_PID" 2>/dev/null; SLEEP_PID=""
run_backup "$c"
check "잠금 주인 프로세스가 죽었으면 잠금 제거 후 정상 실행" bash -c '[[ $0 == 0 ]] && grep -qF "비정상 종료로 남은 잠금" <<< "$1"' "$RC" "$OUT"

echo "[9] 이전 실행이 남긴 .partial 파일 정리"
c="$(make_conf t9)"
mkdir -p "$(root_of "$c")/daily"
echo "garbage" > "$(root_of "$c")/daily/shop_20000101_000000.sql.gz.partial"
run_backup "$c"
check "종료 코드 0, 미완성 파일 삭제" bash -c '[[ $0 == 0 ]] && [[ ! -e $1 ]]' "$RC" "$(root_of "$c")/daily/shop_20000101_000000.sql.gz.partial"

echo "[10] 잘못된 설정값 거부"
c="$(make_conf t10 "RETENTION_DAILY=abc")"
run_backup "$c"
check "종료 코드 2" rc_is 2

echo "[11] 실패 시 Slack Webhook 알림"
HOOK_LOG="$WORK/webhook.log"
python3 - "$HOOK_LOG" > "$WORK/webhook.port" <<'PY' &
import http.server, sys
log = sys.argv[1]
class H(http.server.BaseHTTPRequestHandler):
    def do_POST(self):
        body = self.rfile.read(int(self.headers["Content-Length"]))
        open(log, "ab").write(body + b"\n")
        self.send_response(200); self.end_headers(); self.wfile.write(b"ok")
    def log_message(self, *a): pass
s = http.server.HTTPServer(("127.0.0.1", 0), H)
print(s.server_port, flush=True)
s.serve_forever()
PY
WEBHOOK_PID=$!
for _ in $(seq 20); do [[ -s "$WORK/webhook.port" ]] && break; sleep 0.2; done
c="$(make_conf t11 "MIN_FREE_MB=999999999" "SLACK_WEBHOOK_URL=\"http://127.0.0.1:$(cat "$WORK/webhook.port")/hook\"")"
run_backup "$c"
sleep 0.5
check "Webhook으로 FAILURE 메시지 전송" grep -qF "MySQL 백업 FAILURE" "$HOOK_LOG"

# ---------------------------------------------------------------------------
echo
echo "결과: 통과 $PASS / 실패 $FAIL"
(( FAIL == 0 ))
