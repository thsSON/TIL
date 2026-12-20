#!/bin/bash
# 백업 전용 계정 생성 (최소 권한 원칙)
# 비밀번호를 SQL 파일에 쓰지 않고 환경변수(BACKUP_DB_PASSWORD)로 받는다.
set -euo pipefail

mysql -uroot -p"$MYSQL_ROOT_PASSWORD" <<SQL
CREATE USER IF NOT EXISTS 'backup'@'%' IDENTIFIED BY '${BACKUP_DB_PASSWORD}';
-- mysqldump에 필요한 읽기 권한만 부여 (INSERT/UPDATE/DELETE/DROP 없음)
GRANT SELECT, SHOW VIEW, TRIGGER, LOCK TABLES, EVENT ON *.* TO 'backup'@'%';
FLUSH PRIVILEGES;
SQL
