# MySQL 백업 자동화 학습 기록

> 학습 대상: [`db_backup_script/`](../db_backup_script/) (SystemOps Phase 1)
> 이 폴더는 **이미 만들어진 프로젝트를 내 것으로 만드는 공부 노트**입니다. 코드를 새로 짜는 게 아니라, 한 줄 한 줄 "왜 이렇게 했는지" 설명할 수 있게 되는 것이 목표입니다.

## 📌 학습 목표

1. Shell Script로 만든 자동 백업 시스템의 **동작 원리를 설명**할 수 있다
2. Crontab으로 정기 실행을 설정하고, cron 환경에서 생기는 문제를 이해한다
3. MySQL 백업·복원 과정을 **직접 실행하고, 일부러 망가뜨려 보고, 복구**할 수 있다
4. 면접에서 [INTERVIEW.md](../db_backup_script/INTERVIEW.md)의 질문 10개에 **내 말로** 답할 수 있다

## 🧭 학습 방법

각 단계는 같은 순서로 진행합니다.

| 순서 | 할 일 | 왜 |
|---|---|---|
| ① 읽기 | 개념 설명 + 프로젝트 코드에서 실제로 쓰인 곳 확인 | "어디에 왜 쓰였는지"와 연결해야 기억에 남음 |
| ② 실습 | WSL에서 예제 명령어를 **직접 입력** (복사·붙여넣기 대신 타이핑 권장) | 결과를 눈으로 봐야 이해됨 |
| ③ 망가뜨리기 | 옵션을 빼거나 바꿔서 결과가 어떻게 달라지는지 확인 | 그 옵션이 **왜 필요한지** 알게 됨 |
| ④ 설명하기 | 각 장 끝의 확인 문제를 **보지 않고** 말로 답해 보기 | 면접 대비 |

> 실습은 모두 WSL Ubuntu에서 합니다. 각 장의 실습은 `~/lab01` 같은 연습용 폴더에서 하고, 실제 백업 폴더(`/var/backups/mysql`)는 건드리지 않습니다.

## 🗺️ 학습 단계

| 단계 | 폴더 | 주제 | 다루는 코드 | 상태 |
|:---:|---|---|---|:---:|
| 1 | [01_basics](01_basics/) | 리눅스 기초: 권한·리다이렉션·파이프·종료 코드·텍스트 처리 | `backup.sh` 곳곳 | 🟡 진행 중 |
| 2 | 02_shell_script | Bash 문법: `set -Eeuo pipefail`, 함수, `trap`, `getopts`, 배열, 변수 확장 | `backup.sh` 구조 | ⬜ |
| 3 | 03_mysql | MySQL·mysqldump: 덤프 옵션, `--single-transaction`, 접속 정보 파일, 최소 권한 계정, Docker 실습 환경 | `docker-compose.yml`, `sql/init/`, `my.cnf.example` | ⬜ |
| 4 | 04_backup_sh | `backup.sh` 정독: 실행 흐름, 검증 3단계, `.partial`, 잠금, 보관 정책, 하드 링크, 상태 파일, 알림 | `backup.sh` | ⬜ |
| 5 | 05_restore | 복원 테스트와 장애 복구: 재덤프 비교, 임시 컨테이너, 안전 백업 | `restore_test.sh`, `restore.sh` | ⬜ |
| 6 | 06_offsite | 원격 백업: 3-2-1 원칙, restic, append-only와 랜섬웨어 대비 | `offsite.sh`, `offsite_prune.sh` | ⬜ |
| 7 | 07_cron | 자동 실행: crontab 문법, cron의 최소 환경, 로그 | `cron/mysql-backup.crontab` | ⬜ |
| 8 | 08_tests | 테스트 코드 읽기: 장애를 일부러 만드는 방법 | `tests/*.sh` | ⬜ |
| 9 | 09_dr_drill | 장애 복구 훈련 직접 실행, RPO/RTO 측정 | `docs/DR_DRILL.md` | ⬜ |
| 10 | 10_interview | 면접 질문 10개를 내 말로 다시 쓰기 | `INTERVIEW.md` | ⬜ |

상태: ⬜ 시작 전 · 🟡 진행 중 · ✅ 완료

## 🔗 전체 그림 (먼저 한 번 훑어보기)

```
 [운영 DB: MySQL]
       │  ① backup.sh (매일 02:00)        mysqldump → 검증 → gzip → sha256       ← 4단계
       ▼
 [로컬 백업 /var/backups/mysql] ── ② offsite.sh (02:15) ──▶ [원격 백업 서버]   ← 6단계
       │
       │  ③ restore_test.sh (02:30)  임시 MySQL에 복원해서 원본과 비교          ← 5단계
       ▼
 [상태 파일] → 모니터링(Phase 2)

 장애 시: restore.sh -d DB                                                    ← 5, 9단계
 자동 실행은 cron이 담당                                                       ← 7단계
```

## 📝 학습 일지

| 날짜 | 단계 | 한 일 / 알게 된 것 |
|---|---|---|
| | 1 | 리눅스 기본 명령어 학습 |
| | | |
