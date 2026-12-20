#!/usr/bin/env bash
#
# test_monitoring.sh - 실제 장애를 일으켜 탐지 → 알림 → 복구 → 해결 알림까지 검증 (end-to-end)
#
# 사용법:
#   ./tests/test_monitoring.sh          # 기본 시나리오 (약 5분)
#   ./tests/test_monitoring.sh --cpu    # CPU 부하 시나리오 포함 (약 10분)
#
# 전제: Phase 1 실습 환경과 모니터링 스택이 실행 중
# root 권한이 필요한 시나리오(디스크, node_exporter 중지)는 tests/test_root_alerts.sh

set -uo pipefail
source "$(dirname "$0")/lib.sh"

BACKUP_DIR="$(cd "$MON_DIR/../db_backup_script" && pwd)"
EXPORTER="$MON_DIR/exporters/backup_status_exporter.sh"
WITH_CPU=0
[[ "${1:-}" == "--cpu" ]] && WITH_CPU=1
CPU_PIDS=()

cleanup() {
  ((${#CPU_PIDS[@]})) && kill "${CPU_PIDS[@]}" 2>/dev/null
  docker start backup-lab-mysql mon-mysqld-exporter >/dev/null 2>&1
  rm -f "${BADCONF:-}" /var/lib/prometheus/node-exporter/db_health_test.prom
  [[ -n "${HEALTH_LOOP:-}" ]] && kill "$HEALTH_LOOP" 2>/dev/null
  mysql --defaults-file="$HOME/.my-restore.cnf" -e "DROP DATABASE IF EXISTS mon_t" 2>/dev/null
}
# shellcheck disable=SC2154  # rc 는 trap 문자열 안에서 대입된다
trap 'rc=$?; cleanup; exit $rc' EXIT   # 정리 작업이 종료 코드를 덮어쓰지 않게

echo "[0] 기준 상태"
targets_down="$(curl -s "$PROM/api/v1/targets" | python3 -c '
import json,sys; print(" ".join(t["labels"]["job"] for t in json.load(sys.stdin)["data"]["activeTargets"] if t["health"]!="up"))')"
[[ -z "$targets_down" ]] && ok "모든 수집 대상 up" || bad "down 인 대상: $targets_down"
firing="$(prom_alerts firing | tr '\n' ' ')"
[[ -z "$firing" ]] && ok "firing 알림 없음" || bad "이미 firing 중: $firing (먼저 해결하고 실행하세요)"

# ── 1. MySQL 서비스 중단 ──────────────────────────────────────────────
scenario "MySQL 중단" MySQLDown "" 120 120 \
  "docker stop backup-lab-mysql" \
  "docker start backup-lab-mysql"

# ── 2. 모니터링 에이전트(exporter) 중단 ────────────────────────────────
scenario "mysqld_exporter 중단" TargetDown "job=mysql" 150 120 \
  "docker stop mon-mysqld-exporter" \
  "docker start mon-mysqld-exporter"

# ── 3. 서비스 DB 삭제 (서버는 살아 있음) ─────────────────────────────
# shop 대신 테스트 전용 DB(mon_t)를 쓰고, 점검 결과는 별도 파일(db_health_test.prom)에 기록한다
ADMIN=(mysql --defaults-file="$HOME/.my-restore.cnf")
TEST_PROM=/var/lib/prometheus/node-exporter/db_health_test.prom
health_test() { DB_HEALTH_EXTRA="mon_t|SELECT COUNT(*) FROM mon_t.t" "$MON_DIR/exporters/db_health_exporter.sh" "$TEST_PROM"; }
"${ADMIN[@]}" -e "CREATE DATABASE IF NOT EXISTS mon_t; CREATE TABLE IF NOT EXISTS mon_t.t (id INT)" 2>/dev/null
health_test
sleep 20   # 정상 값(1)이 먼저 수집되도록
scenario "서비스 DB 삭제 (MySQL은 정상)" DatabaseCheckFailed "db=mon_t" 150 150 \
  '"${ADMIN[@]}" -e "DROP DATABASE mon_t"; health_test; (while sleep 15; do health_test; done) & HEALTH_LOOP=$!' \
  'kill $HEALTH_LOOP; "${ADMIN[@]}" -e "CREATE DATABASE mon_t; CREATE TABLE mon_t.t (id INT)"; health_test'
if is_firing MySQLDown; then bad "DB 삭제인데 MySQLDown 이 울림 (구분 실패)"; else ok "MySQLDown 은 울리지 않음 (서버 장애와 서비스 장애를 구분)"; fi
"${ADMIN[@]}" -e "DROP DATABASE IF EXISTS mon_t" 2>/dev/null
rm -f "$TEST_PROM"

# ── 4. 백업 작업 실패 ────────────────────────────────────────────────
# 실제 백업 디렉토리에 FAILURE 상태를 기록하게 만든다 (디스크 여유 공간 기준을 비현실적으로 높여서)
BADCONF="$(mktemp)"
printf 'BACKUP_ROOT="/var/backups/mysql"\nMIN_FREE_MB=999999999\n' > "$BADCONF"
scenario "백업 실패" BackupJobFailed "type=local" 90 120 \
  "$BACKUP_DIR/backup.sh -c $BADCONF; $EXPORTER" \
  "$BACKUP_DIR/backup.sh; $EXPORTER"

# ── 5. CPU 과부하 (선택) ─────────────────────────────────────────────
if (( WITH_CPU )); then
  start_cpu() { for _ in $(seq "$(nproc)"); do (while :; do :; done) & CPU_PIDS+=($!); done; }
  stop_cpu()  { kill "${CPU_PIDS[@]}" 2>/dev/null; CPU_PIDS=(); }
  scenario "CPU 과부하 (코어 $(nproc)개 전부 사용)" HighCPUUsage "" 300 300 start_cpu stop_cpu
fi

print_summary
(( FAIL == 0 ))
