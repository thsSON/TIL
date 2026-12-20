#!/usr/bin/env bash
#
# setup.sh - 모니터링 스택 최초 설정 (한 번만 실행, 다시 실행해도 안전)
#
#   1) .env 가 없으면 무작위 비밀번호로 생성
#   2) MySQL 에 mysqld_exporter 전용 계정 생성 (최소 권한) → mysqld-exporter/my.cnf 작성
#   3) 백업 지표 변환·서비스 점검 스크립트를 cron 에 등록 (1분마다)
#
# 전제: Phase 1 MySQL 컨테이너 실행 중, ~/.my-restore.cnf (관리자 계정) 존재,
#       node_exporter textfile 디렉토리에 쓰기 권한 (아래 sudo 명령으로 한 번 설정)
#         sudo chgrp "$USER" /var/lib/prometheus/node-exporter && sudo chmod 2775 /var/lib/prometheus/node-exporter

set -euo pipefail
cd "$(dirname "$0")/.."
MON_DIR="$(pwd)"
ADMIN_CNF="${ADMIN_CNF:-$HOME/.my-restore.cnf}"

# 1) .env
if [[ ! -f .env ]]; then
  umask 077
  printf 'GRAFANA_ADMIN_PASSWORD=%s\nEXPORTER_DB_PASSWORD=%s\n' "$(openssl rand -hex 12)" "$(openssl rand -hex 16)" > .env
  echo "[1] .env 생성 (Grafana admin 비밀번호는 .env 에서 확인)"
else
  echo "[1] .env 이미 있음"
fi
grep -q '^RENDERER_TOKEN=' .env || printf 'RENDERER_TOKEN=%s\n' "$(openssl rand -hex 16)" >> .env
EXPORTER_PW="$(sed -n 's/^EXPORTER_DB_PASSWORD=//p' .env)"

# 2) exporter 계정
#   PROCESS            : 실행 중인 쿼리·InnoDB 상태 조회
#   REPLICATION CLIENT : 복제 상태 조회
#   SELECT ON performance_schema.* : 성능 지표 조회 (업무 DB 데이터는 읽을 수 없음)
#   MAX_USER_CONNECTIONS 3 : 모니터링이 DB 연결을 잡아먹지 않도록 제한
mysql --defaults-file="$ADMIN_CNF" <<SQL
CREATE USER IF NOT EXISTS 'exporter'@'%' IDENTIFIED BY '${EXPORTER_PW}' WITH MAX_USER_CONNECTIONS 3;
ALTER USER 'exporter'@'%' IDENTIFIED BY '${EXPORTER_PW}';
GRANT PROCESS, REPLICATION CLIENT ON *.* TO 'exporter'@'%';
GRANT SELECT ON performance_schema.* TO 'exporter'@'%';
SQL
sed "s/^password=.*/password=${EXPORTER_PW}/" mysqld-exporter/my.cnf.example | grep -v '^#' > mysqld-exporter/my.cnf
echo "[2] MySQL exporter 계정 생성, mysqld-exporter/my.cnf 작성"

# 3) cron (기존 crontab 은 유지하고 이 항목만 추가·갱신)
LINE1="* * * * * $MON_DIR/exporters/backup_status_exporter.sh >> /var/backups/mysql/logs/cron.log 2>&1  # backup-metrics"
LINE2="* * * * * $MON_DIR/exporters/db_health_exporter.sh >> /var/backups/mysql/logs/cron.log 2>&1  # db-health"
{ crontab -l 2>/dev/null | grep -vE '# (backup-metrics|db-health)$' || true; echo "$LINE1"; echo "$LINE2"; } | crontab -
echo "[3] cron 등록: 백업 지표·서비스 점검 1분마다 갱신"
