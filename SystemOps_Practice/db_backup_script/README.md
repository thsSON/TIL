# 🗂️ MySQL 백업·복구 시스템

> SystemOps Practice **Phase 1** · 전체 계획은 [ROADMAP.md](../ROADMAP.md)를 참고하세요.

## 📌 프로젝트 목적

"백업 파일이 생기는 것"에서 멈추지 않고, **운영 환경에서 믿고 쓸 수 있는 백업**을 목표로 합니다.

- 백업이 **정상적으로 끝났는지 검증**할 수 있어야 한다
- 백업이 실패해도 **예전 백업이 사라지지 않아야** 한다
- 실패하면 **사람이 바로 알 수 있어야** 한다
- 모니터링 시스템이 **백업 상태를 읽을 수 있어야** 한다
- 운영 서버가 장악되거나 디스크가 망가져도 **다른 곳의 백업으로 복구할 수 있어야** 한다

## 🏗️ 구성도

```
 [운영 DB: MySQL]                              [원격 백업 서버: restic rest-server]
       │  ① backup.sh (02:00)                        ▲  append-only: 추가만 가능, 삭제 불가
       ▼  mysqldump → 검증 → gzip → sha256            │  private-repos: 계정별 저장소 분리
 [로컬 백업 /var/backups/mysql] ── ② offsite.sh ──────┘  (02:15, 클라이언트에서 암호화 후 전송)
       │                                              │
       │  ③ restore_test.sh (02:30)                   │  ④ offsite_prune.sh (매주, 백업 서버 관리자)
       ▼  임시 MySQL 컨테이너에 복원 → 재덤프 비교      │     보관 정책 적용 + 전체 데이터 검사
 [backup_status / offsite_status / restore_status] → Phase 2 모니터링

 장애 시: restore.sh -d DB   (로컬 백업)
          restore.sh -d DB -o (로컬 백업까지 유실 → 원격 백업에서)
```

## 🧩 주요 기능

| 기능 | 구현 |
|---|---|
| DB별 백업 | `mysqldump --single-transaction` → gzip, `DB명_YYYYmmdd_HHMMSS.sql.gz` |
| 백업 검증 | ① gzip 무결성 ② 덤프 완료 표시(`-- Dump completed`) ③ 최소 크기 |
| 체크섬 | 파일마다 `.sha256` 생성, `sha256sum -c`로 검증 가능 |
| 보관 정책 | 일간 7개 / 주간 4개 / 월간 3개 (DB별, **개수 기준**) |
| 안전 장치 | 중복 실행 잠금, 디스크 여유 공간 확인, 미완성 파일(`.partial`) 정리 |
| 보안 | 접속 정보는 `~/.my.cnf`(600)로 분리, `umask 077`, 백업 전용 최소 권한 계정 |
| 알림 | 실패하거나 일부만 성공하면 Slack 알림 |
| 상태 파일 | `backup_status`에 마지막 결과와 성공 시각 기록 (Phase 2 모니터링 연동용) |
| **복원 테스트** | `restore_test.sh`: 임시 MySQL 컨테이너에 복원 → **다시 덤프해서 원본 백업과 비교** → 테이블별 행 수 리포트 |
| **원격 백업** | `offsite.sh`: restic으로 원격 백업 서버에 암호화·중복 제거 전송, 전송 후 `restic check` |
| **랜섬웨어 대비** | 백업 서버를 append-only로 운영 → 운영 서버는 원격 백업을 지울 수 없음. 정리는 백업 서버 쪽 `offsite_prune.sh`만 가능 |
| **장애 복구** | `restore.sh`: 검증 → DB 이름 입력 확인 → 복구 직전 상태 안전 백업 → 복원 → 검증, 단계별 소요 시간 기록 |
| 자동 실행 | crontab: 02:00 백업, 02:15 원격 전송, 02:30 복원 테스트, 일요일 04:00 원격 정리 |

## 📁 구성

```
db_backup_script/
├── backup.sh              # ① 로컬 백업
├── offsite.sh             # ② 원격 백업 서버로 암호화 전송
├── restore_test.sh        # ③ 복원 테스트
├── offsite_prune.sh       # ④ [백업 서버 쪽] 원격 스냅샷 정리 + 전체 검사
├── restore.sh             # 장애 복구
├── backup.conf.example    # 설정 예시 → backup.conf
├── my.cnf.example         # 백업 계정 접속 정보 → ~/.my.cnf
├── restore.cnf.example    # 복구용 관리자 계정 접속 정보 → ~/.my-restore.cnf
├── restic.env.example     # 원격 저장소 접속 정보 → ~/.restic.env
├── docker-compose.yml     # 실습 환경: MySQL 8.0 + rest-server
├── .env.example           # docker-compose 비밀번호 → .env
├── INTERVIEW.md           # 면접 예상 질문과 답변
├── docs/DR_DRILL.md       # 장애 복구 훈련 절차서 (RPO/RTO)
├── cron/mysql-backup.crontab  # cron 스케줄
├── sql/init/
│   ├── 01_sample_data.sql # 샘플 DB (shop, hr)
│   └── 02_backup_user.sh  # 백업 전용 계정 (읽기 권한만)
├── tests/
│   ├── test_backup.sh            # backup.sh 정상·장애 시나리오 (23개)
│   ├── test_restore.sh           # restore_test.sh 손상 백업 감지 (9개)
│   └── test_offsite_restore.sh   # offsite.sh·restore.sh 원격 백업·장애 복구 (19개)
└── evidence/              # 실제 실행 결과 기록
```

백업 결과 디렉토리:

```
$BACKUP_ROOT/
├── daily/     shop_20261220_010000.sql.gz, shop_20261220_010000.sql.gz.sha256, ...
├── weekly/    (WEEKLY_DAY 요일의 백업, 하드 링크)
├── monthly/   (MONTHLY_DAY 날짜의 백업, 하드 링크)
├── pre_restore/  (restore.sh가 복구 직전에 남긴 현재 상태)
├── logs/backup.log, offsite.log, restore_test.log, restore.log, cron.log
├── backup_status      # 마지막 백업 결과
├── offsite_status     # 마지막 원격 전송 결과
└── restore_status     # 마지막 복원 테스트 결과
```

## 🧪 실행 방법

### 1. 실습 환경 준비 (Linux / WSL)

```bash
sudo apt install mysql-client restic cron
cp .env.example .env              # 비밀번호 수정
docker compose up -d --wait       # MySQL 127.0.0.1:3307, 백업 서버 127.0.0.1:8000
```

### 2. 접속 정보와 설정

```bash
cp my.cnf.example ~/.my.cnf && chmod 600 ~/.my.cnf    # password를 .env의 BACKUP_DB_PASSWORD로 변경
cp backup.conf.example backup.conf && chmod 600 backup.conf
cp restore.cnf.example ~/.my-restore.cnf && chmod 600 ~/.my-restore.cnf   # 복구용 관리자 계정
cp restic.env.example ~/.restic.env && chmod 600 ~/.restic.env           # 원격 저장소 접속 정보
printf '%s' '<.env의 RESTIC_PASSWORD>' > ~/.restic-password && chmod 600 ~/.restic-password
sudo mkdir -p /var/backups/mysql && sudo chown "$USER" /var/backups/mysql
./offsite.sh --init                 # 원격 저장소 최초 생성 (한 번만)
```

> ⚠️ `RESTIC_PASSWORD`를 잃어버리면 원격 백업을 **절대 복구할 수 없습니다.** 서버 밖의 안전한 곳(비밀번호 관리자 등)에 따로 보관하세요.

### 3. 실행

```bash
./backup.sh                 # 같은 폴더의 backup.conf 사용
./backup.sh -c /etc/mysql-backup/backup.conf
```

### 4. 복원 테스트

```bash
./restore_test.sh                       # DB별 가장 최근 일간 백업을 검사
./restore_test.sh -f /var/backups/mysql/daily/shop_20261220_020000.sql.gz
```

### 5. 원격 백업과 장애 복구

```bash
./offsite.sh                        # 로컬 백업을 원격 백업 서버로 전송
./restore.sh -d shop                # 로컬 최신 백업으로 shop 복구 (DB 이름 입력 확인)
./restore.sh -d shop -o             # 원격 백업 서버의 최신 스냅샷으로 복구
./offsite_prune.sh --dry-run        # [백업 서버 쪽] 지울 스냅샷 미리 보기
```

장애 복구 훈련 절차는 [docs/DR_DRILL.md](docs/DR_DRILL.md)를 참고하세요.

### 6. crontab 등록

```bash
crontab cron/mysql-backup.crontab       # 파일 안의 APP 경로를 설치 위치에 맞게 수정
crontab -l
```

### 7. 백업 확인

```bash
cd /var/backups/mysql/daily && sha256sum -c *.sha256     # 체크섬 검증
cat /var/backups/mysql/backup_status                      # 마지막 백업 결과
cat /var/backups/mysql/restore_status                     # 마지막 복원 테스트 결과
cat /var/backups/mysql/offsite_status                     # 마지막 원격 전송 결과
```

### 8. 테스트 실행

```bash
./tests/test_backup.sh            # 약 30초
./tests/test_restore.sh           # 약 1분 (임시 컨테이너를 여러 번 띄움)
./tests/test_offsite_restore.sh   # 약 40초 (테스트 전용 DB drill_t 사용, shop/hr은 건드리지 않음)
```

## 🚦 종료 코드

| 코드 | backup.sh | offsite.sh | restore_test.sh | restore.sh |
|:---:|---|---|---|---|
| 0 | 모든 DB 백업 성공 | 전송·검사 성공 | 모두 통과 | 복구·검증 성공 |
| 1 | 일부 또는 전체 실패 | 저장소 접속·전송·검사 실패 | 하나 이상 실패 | 복원 실패 |
| 2 | 설정·환경 오류 (디스크 부족 포함) | 설정·환경 오류 | 설정·환경 오류 | 설정·검증 오류 (손상, DB 이름 불일치) |
| 3 | 이전 백업이 아직 실행 중 | | | |
| 4 | | | | 사용자가 취소 |

## 💡 설계 시 고민한 점

**1. 왜 "7일 지난 파일 삭제"가 아니라 "최근 7개 유지"인가?**
`find -mtime +7 -delete` 방식은 백업이 일주일 넘게 조용히 실패하면 **마지막 정상 백업까지 지워 버립니다.**
개수 기준으로 정리하고, 오늘 백업에 성공한 DB만 정리하도록 해서 실패가 이어져도 예전 백업이 남게 했습니다.

**2. 왜 `.partial` 파일에 먼저 쓰는가?**
덤프 도중에 서버가 죽으면 반쯤 쓰인 파일이 정상 백업처럼 남을 수 있습니다.
임시 파일에 쓰고 **검증을 통과한 뒤에만** 최종 이름으로 바꿉니다(`mv`는 원자적).

**3. 덤프 완료 표시를 왜 확인하는가?**
`mysqldump | gzip` 파이프라인은 중간에 끊겨도 gzip 자체는 정상 파일이 될 수 있습니다.
`set -o pipefail`로 종료 코드를 잡고, 파일 끝의 `-- Dump completed`까지 확인해 이중으로 검증합니다.

**4. 왜 if 안에서 호출하는 함수는 단계마다 직접 확인하는가?**
bash의 `set -e`는 `if 함수; then` 처럼 조건문 안에서 호출한 함수 내부에서는 **동작하지 않습니다.**
그래서 `backup_database` 안의 모든 단계에서 직접 실패를 확인하고 `return 1` 합니다.

**5. 주간/월간 보관본은 왜 하드 링크인가?**
같은 파일을 복사하지 않아 디스크를 추가로 쓰지 않고, 일간본이 지워져도 주간본은 남습니다.

**6. 비밀번호는 어디에 두는가?**
`mysqldump -p비밀번호`는 `ps`로 다른 사용자에게 보입니다. 권한 600인 `~/.my.cnf`로 분리했고,
Slack Webhook URL도 curl 설정을 stdin으로 넘겨 프로세스 목록에 보이지 않게 했습니다.

**7. 왜 `--defaults-extra-file`이 아니라 `--defaults-file`인가? (실제 환경 테스트에서 발견한 버그)**
처음에는 `--defaults-extra-file`을 썼는데, 이 옵션은 지정한 파일을 **추가로** 읽을 뿐 `~/.my.cnf`도 그 뒤에 읽습니다.
그래서 설정에서 다른 접속 정보 파일을 지정해도 `~/.my.cnf`의 계정으로 조용히 접속했습니다(잘못된 비밀번호 파일을 줘도 백업 성공).
가짜 명령어로 한 로직 테스트에서는 드러나지 않았고, 실제 MySQL에서 장애 테스트를 돌리면서 발견했습니다.
지정한 파일 하나만 읽는 `--defaults-file`로 바꿨습니다.

**8. 복원 테스트는 왜 "테이블 수·행 수 비교"가 아니라 "재덤프 비교"인가?**
행 수가 같아도 값이 바뀌었을 수 있고, 원본 DB와 비교하는 방식은 원본이 이미 삭제된 장애 상황에서는 쓸 수 없습니다.
복원한 DB를 같은 옵션으로 다시 덤프해서 원본 백업 파일과 비교하면(덤프 시각 같은 주석 줄 제외) 스키마, 데이터, 프로시저가 모두 그대로인지 원본 DB 없이 확인할 수 있습니다.
실제로 덤프 헤더는 엄격 모드를 끄기 때문에, 잘못된 값이 들어 있으면 오류 없이 반올림되어 복원됩니다. 행 수 비교로는 놓치는 이런 경우를 재덤프 비교로 잡아냅니다(`test_restore.sh` 5번).

**9. 복원 테스트 컨테이너는 어떻게 격리하는가?**
매번 새 컨테이너를 띄우고 무작위 root 비밀번호를 쓰며, 포트는 `127.0.0.1`의 임의 포트에만 엽니다. 끝나면(실패하거나 중단돼도) `trap`으로 컨테이너를 지웁니다.

**10. 원격 저장소는 왜 MinIO가 아니라 restic rest-server인가?**
처음 계획은 MinIO(S3 호환)였지만, 2025년 말부터 MinIO 무료 Docker 이미지 배포가 중단되어 실제로 받을 수 없었습니다.
대신 restic 공식 백업 서버인 rest-server를 썼고, 결과적으로 **append-only 모드**라는 보안 이점을 얻었습니다.
S3는 버킷 권한만으로는 "쓰기는 되지만 삭제는 안 됨"을 만들기 까다롭지만(Object Lock 필요), rest-server는 옵션 하나로 됩니다.

**11. 운영 서버가 원격 백업을 못 지우면, 오래된 백업은 누가 정리하는가?**
백업 서버 관리자가 저장소 디렉토리에 직접 접근해서 정리합니다(`offsite_prune.sh` → `offsite-admin` 컨테이너).
운영 서버(공격받을 수 있는 쪽)와 백업 정리 권한(백업 서버 쪽)을 분리하는 것이 핵심입니다.
같은 작업에서 `restic check --read-data`로 저장된 데이터를 실제로 모두 읽어 손상 여부를 확인합니다.

**12. `restore.sh`는 왜 복구 전에 현재 상태를 백업하는가?**
장애 복구는 급하게 하므로 실수하기 쉽습니다(엉뚱한 백업 선택, 장애가 아닌데 복구 등).
복구 직전 상태를 `pre_restore/`에 남겨 두면 되돌릴 수 있고, 장애 이후에 들어온 데이터를 나중에 골라 살릴 수도 있습니다.
같은 이유로 DB 이름을 직접 입력해야 진행하고, 백업 파일 안의 DB 이름이 대상과 다르면 거부합니다.

**13. 테스트로 알게 된 restic의 함정**
restic 0.18은 append-only 서버가 스냅샷 삭제를 403으로 거부해도 **종료 코드 0**을 돌려줬습니다.
또 원격 서버가 죽어 있으면 오래 재시도하며 멈춰 있어서, `offsite.sh`의 접속 확인에 `timeout`을 걸었습니다(실패 판정 15초).

## ✅ 검증 결과 (2026-12-20, 실제 MySQL 환경)

환경: Ubuntu 26.04.1 LTS (WSL2) · Docker · MySQL 서버 8.0.46 · mysqldump 8.4.13
원본 출력: [`evidence/`](evidence/)

### backup.sh — `tests/test_backup.sh` 23/23 통과

| # | 시나리오 | 기대 결과 | 결과 |
|---|---|---|:---:|
| 1 | 정상 백업 (shop, hr) | 백업·체크섬 생성, `sha256sum -c` OK, 프로시저 포함, 종료 코드 0 | ✅ |
| 2 | 보관 개수 초과 (일간 3개 설정, 5회 실행) | DB별 최근 3개와 체크섬만 남음 | ✅ |
| 3 | 일부 DB 실패 | 종료 코드 1, `PARTIAL`, 성공한 DB는 백업됨 | ✅ |
| 4 | 접속 정보 오류 | 종료 코드 2, `FAILURE`, 마지막 성공 시각 유지 | ✅ |
| 5 | DB 서버 접속 불가 | 종료 코드 2 | ✅ |
| 6 | 디스크 여유 공간 부족 | 종료 코드 2, 백업 파일 만들지 않음 | ✅ |
| 7 | 불완전한 덤프 (완료 표시 없음) | 종료 코드 1, 파일과 `.partial` 남기지 않음 | ✅ |
| 8 | 중복 실행 / 비정상 종료로 남은 잠금 | 종료 코드 3 / 잠금 제거 후 정상 실행 | ✅ |
| 9 | 이전 실행이 남긴 `.partial` | 시작할 때 정리 | ✅ |
| 10 | 잘못된 설정값 | 종료 코드 2 | ✅ |
| 11 | 실패 시 Slack 알림 | 로컬 가짜 Webhook 서버가 FAILURE 메시지 수신 | ✅ |

### restore_test.sh — `tests/test_restore.sh` 9/9 통과

| # | 시나리오 | 기대 결과 | 결과 |
|---|---|---|:---:|
| 1 | 정상 백업 | 복원 → 재덤프 일치 → `customers=3, orders=4` | ✅ |
| 2 | 백업 파일 변조 | 체크섬 불일치로 실패 | ✅ |
| 3 | gzip 손상 (체크섬은 일치) | gzip 검사에서 실패 | ✅ |
| 4 | SQL 오류가 있는 백업 | 복원 단계에서 실패 | ✅ |
| 5 | 복원은 되지만 값이 조용히 바뀌는 백업 | 재덤프 비교에서 차이 감지 | ✅ |
| 6 | 테이블 정의가 없는 백업 | 실패 | ✅ |
| 7 | 존재하지 않는 파일 | 실패 | ✅ |
| 8 | 상태 파일 기록 | `last_result=SUCCESS`, `last_success_epoch` 기록 | ✅ |

### offsite.sh · restore.sh — `tests/test_offsite_restore.sh` 19/19 통과

| # | 시나리오 | 기대 결과 | 결과 |
|---|---|---|:---:|
| 1 | 원격 백업 전송 | 스냅샷 생성, `restic check` 통과, `offsite_status` SUCCESS | ✅ |
| 2 | 잘못된 암호화 비밀번호로 접근 | 거부 (`wrong password`) | ✅ |
| 3 | 운영 서버에서 원격 스냅샷 삭제 시도 | 백업 서버가 **403**으로 거부, 스냅샷 유지 | ✅ |
| 4 | 원격 백업 서버 접속 불가 | 제한 시간(15초) 안에 실패 판정, 종료 코드 1, 마지막 성공 시각 유지 | ✅ |
| 5 | DB 삭제 → 로컬 백업으로 복구 | 5행 복구, DB가 없었으므로 안전 백업 건너뜀 | ✅ |
| 6 | 백업 이후 데이터가 있는 상태에서 복구 | 백업 시점으로 복구, 복구 직전 상태(6번 행)가 `pre_restore/`에 저장 | ✅ |
| 7 | 로컬 백업 디스크 유실 → 원격에서 복구 (`-o`) | 원격 스냅샷에서 5행 복구 | ✅ |
| 8 | 손상된 백업으로 복구 시도 | 종료 코드 2, 기존 DB 그대로 | ✅ |
| 9 | 다른 DB의 백업 파일로 복구 시도 | 종료 코드 2 (DB 이름 불일치) | ✅ |
| 10 | 확인 질문에 잘못된 이름 입력 / 터미널 없이 `-y` 없음 | 종료 코드 4, DB 변경 없음 | ✅ |

### 운영 확인

| 항목 | 결과 |
|---|---|
| 백업 계정 권한 | `SELECT, LOCK TABLES, SHOW VIEW, EVENT, TRIGGER`만 보유 (쓰기·삭제 권한 없음) |
| cron 실행 | 임시로 1분 주기 항목을 등록해 cron이 `backup.sh`를 실행하는 것 확인 후 정식 스케줄로 교체 |
| cron 환경에서 복원 테스트 | 최소 환경 변수(`env -i`)로 `restore_test.sh` 실행 → 통과 |
| 복원 테스트 소요 시간 | 약 9초 (임시 MySQL 기동 8초 + 복원·검증 1초, 샘플 데이터 기준) |
| 원격 백업 | 최초 전송 약 2초, 이후에는 중복 제거로 변경분만 전송 |
| 백업 서버 쪽 정리 | `offsite_prune.sh`: 보관 정책 적용 + `restic check --read-data` → `no errors were found` |
| cron 환경에서 원격 전송 | `env -i` 최소 환경에서 `offsite.sh` 실행 → 성공 |

> ⚠️ 실습 환경의 한계: WSL은 Windows에 로그인해 있고 배포판이 실행 중일 때만 cron이 동작합니다.

## 🔜 다음 단계

- [ ] **장애 복구 훈련 (직접 실습, Phase 2 이후):** 모니터링 알림으로 탐지 → [docs/DR_DRILL.md](docs/DR_DRILL.md)대로 복구 → 실측 RTO를 `docs/reports/`에 보고서로 기록
- [x] restic으로 원격 백업 서버에 암호화 전송 (3-2-1 원칙)
- [x] RPO/RTO 목표 정의 (RPO 24시간, RTO 30분 → [DR_DRILL.md](docs/DR_DRILL.md))
- [ ] (심화) binlog 기반 특정 시점 복구(PITR)로 RPO 줄이기
- [ ] (심화) 원격 백업 서버에 TLS 적용
