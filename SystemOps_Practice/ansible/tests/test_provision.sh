#!/usr/bin/env bash
#
# test_provision.sh - 재현성 테스트: 새 서버를 처음부터 만들어 구성 → 재실행(멱등성) → 검증
#
#   ./tests/test_provision.sh            (약 5~10분, 패키지 다운로드 포함)
#
#   1) lab.sh reset        : 서버를 지우고 "갓 만든 서버" 상태로 다시 생성
#   2) site.yml 1차 실행    : 처음부터 구성 (소요 시간 측정)
#   3) site.yml 2차 실행    : 멱등성 확인 → 바뀐 작업(changed)이 0 이어야 통과
#   4) verify.yml          : 실제 동작 검증 (SSH, 서비스, 방화벽, 백업·복구, 모니터링, 보안 점검)

set -uo pipefail
cd "$(dirname "$0")/.." || exit 2
LOGS="${LOGS:-/tmp/ansible_runs}"
mkdir -p "$LOGS"
PASS=0; FAIL=0
ok()  { echo "  ✅ $*"; PASS=$((PASS + 1)); }
bad() { echo "  ❌ $*"; FAIL=$((FAIL + 1)); }
recap() { grep -A2 'PLAY RECAP' "$1" | grep -E 'ok=' | head -n 1 | sed 's/^ *//'; }
field() { recap "$1" | grep -oE "$2=[0-9]+" | cut -d= -f2; }

echo "[1] 새 서버 생성 (lab.sh reset)"
rm -f ../monitoring/prometheus/targets/srv-new.yml
./lab/lab.sh reset >/dev/null 2>&1 && ok "srv-new 생성 (systemd, SSH, ops 계정만 있는 상태)" || { bad "서버 생성 실패"; exit 1; }

echo "[2] site.yml 1차 실행 (처음부터 구성)"
t0=$SECONDS
./run.sh site.yml > "$LOGS/run1.log" 2>&1; rc=$?
t1=$(( SECONDS - t0 ))
if (( rc == 0 )); then ok "구성 완료 ${t1}초: $(recap "$LOGS/run1.log")"; else bad "실패 (rc=$rc): $(recap "$LOGS/run1.log")"; grep -E 'fatal|FAILED' "$LOGS/run1.log" | head -5; fi

echo "[3] site.yml 2차 실행 (멱등성: 바뀐 작업 0 이어야 함)"
t0=$SECONDS
./run.sh site.yml > "$LOGS/run2.log" 2>&1; rc=$?
t2=$(( SECONDS - t0 ))
changed="$(field "$LOGS/run2.log" changed)"
if (( rc == 0 )) && [[ "$changed" == "0" ]]; then ok "멱등성 확인 ${t2}초: $(recap "$LOGS/run2.log")"
else
  bad "2차 실행에서 바뀐 작업 ${changed:-?}개 (rc=$rc)"
  grep -B1 -E '^changed:' "$LOGS/run2.log" | grep -E '^TASK' | head -10
fi

echo "[4] verify.yml (실제 동작 검증)"
./run.sh verify.yml > "$LOGS/verify.log" 2>&1; rc=$?
if (( rc == 0 )); then ok "검증 통과: $(recap "$LOGS/verify.log")"; else bad "검증 실패: $(recap "$LOGS/verify.log")"; grep -E 'fatal|FAILED|msg' "$LOGS/verify.log" | head -10; fi
grep -E '"(전체|양호율|소요 시간)' "$LOGS/verify.log" | sed 's/^ */     /' | head -5

echo
echo "결과: 통과 $PASS / 실패 $FAIL  (1차 구성 ${t1}초, 2차 ${t2}초)  로그: $LOGS"
(( FAIL == 0 ))
