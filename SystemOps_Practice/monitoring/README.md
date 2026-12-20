# 📈 서버·DB·백업 통합 모니터링

> SystemOps Practice **Phase 2** · 전체 계획은 [ROADMAP.md](../ROADMAP.md)를 참고하세요.

## 📌 목적

Phase 1에서 백업 시스템을 만들었지만, **사람이 로그를 열어 보지 않으면 실패를 모르는** 상태였습니다.
이 단계에서는 장애가 나면 **시스템이 먼저 알려 주는** 상태를 목표로 합니다.

- 서버(CPU, 메모리, 디스크, 네트워크)와 MySQL 상태를 한 화면에서 본다
- 백업이 실패하거나 **아예 실행되지 않으면** 알림이 온다
- 알림이 너무 많아서 무시하게 되지 않도록 묶고 걸러서 보낸다
- 알림 규칙이 맞는지 **테스트로 증명**한다

## 🏗️ 구성도

```
 [DB 서버: Ubuntu]
   node_exporter (systemd, :9100) ─────────────┐
     └ textfile collector ← backup.prom        │   (1분마다 backup_status_exporter.sh 가 Phase 1 상태 파일을 지표로 변환)
                           ← db_health.prom    │   (1분마다 db_health_exporter.sh 가 서비스 쿼리를 실행해 결과 기록)
 [MySQL 컨테이너] ← mysqld_exporter (:9104) ───┤
                                              ▼
                                   [Prometheus :9090]  15초마다 수집, 알림 규칙 23개 평가
                                      │          │
                                      ▼          ▼
                      [Alertmanager :9093]   [Grafana :3000]
                       묶기·억제·반복         대시보드 (JSON 코드로 관리)
                            │
                            ▼
                  [alert-sink] (실습용 수신처, 운영에서는 Slack)
```

모든 웹 UI는 `127.0.0.1`에만 열려 있습니다.

## 🚨 알림 규칙

| 그룹 | 알림 | 조건 | 심각도 |
|---|---|---|---|
| 서버 | TargetDown | 수집 대상이 1분 넘게 응답 없음 | critical |
| | HighCPUUsage | CPU 85% 초과가 2분 지속 | warning |
| | HighMemoryUsage | 메모리 90% 초과가 5분 지속 | warning |
| | DiskSpaceLow / Critical | 디스크 80% / 90% 초과 (읽기 전용 제외) | warning / critical |
| | DiskWillFillIn24h | 최근 6시간 추세로 24시간 안에 가득 참 | warning |
| MySQL | MySQLDown | 접속 불가 30초 지속 | critical |
| | DatabaseCheckFailed | 서비스 점검 쿼리(shop, hr) 실패 1분 지속. 서버는 살아 있어도 DB 삭제 등을 탐지 | critical |
| | MySQLTooManyConnections | 연결 수가 max_connections의 80% 초과 | warning |
| 백업 | BackupJobFailed | 로컬 백업·원격 전송·복원 테스트 중 하나라도 실패 | critical |
| | BackupTooOld | 26시간 넘게 성공 없음 (cron 중단, 서버 꺼짐 대비) | critical |
| | BackupStatusMissing | 상태 파일 없음 | warning |
| | BackupMetricsStale / Missing | 백업 지표가 10분 넘게 갱신 안 됨 / 파일 없음 | warning |
| | BackupSizeDropped | 백업 크기가 최근 7일 최대치의 절반 미만 | warning |

| 보안 | FirewallDisabled 외 7개 | Phase 3 연동. [security_hardening/README.md](../security_hardening/README.md) 참고 | |

**억제 규칙** (원인 알림이 울리면 결과 알림은 숨김)
- 같은 대상·마운트에 critical이 있으면 warning 숨김 (디스크 90%면 80% 알림 생략)
- node_exporter가 죽으면 "백업 지표 갱신 안 됨" 숨김
- MySQL이 죽으면 "연결 수 과다" 숨김

## 📁 구성

```
monitoring/
├── docker-compose.yml          # Prometheus, Alertmanager, Grafana, mysqld_exporter, alert-sink
├── prometheus/
│   ├── prometheus.yml          # 수집 대상
│   ├── rules/alerts.yml        # 알림 규칙 23개 (서버·MySQL·백업·보안)
│   └── tests/alerts_test.yml   # 알림 규칙 단위 테스트 (promtool)
├── alertmanager/alertmanager.yml   # 묶기·억제·수신처
├── grafana/
│   ├── provisioning/           # 데이터 소스·대시보드 자동 등록
│   └── dashboards/overview.json    # 운영 현황 대시보드
├── exporters/
│   ├── backup_status_exporter.sh   # 백업 상태 → Prometheus 지표
│   └── db_health_exporter.sh       # 서비스 점검 쿼리 → Prometheus 지표
├── alert-sink/sink.py          # 실습용 알림 수신 서버
├── mysqld-exporter/my.cnf.example
├── scripts/
│   ├── setup.sh                # 최초 설정 (.env, exporter 계정, cron)
│   └── capture_dashboard.sh    # 대시보드 PNG 저장
├── tests/
│   ├── test_monitoring.sh      # 장애 주입 테스트 (MySQL, exporter, 백업, CPU)
│   ├── test_root_alerts.sh     # 장애 주입 테스트 (디스크, node_exporter) - root
│   └── lib.sh
├── evidence/                   # 실행 결과, 대시보드 캡처
└── INTERVIEW.md                # 면접 예상 질문
```

## 🧪 실행 방법

```bash
# 1) node_exporter 설치 (서버에 직접)
sudo apt install prometheus-node-exporter
sudo chgrp "$USER" /var/lib/prometheus/node-exporter && sudo chmod 2775 /var/lib/prometheus/node-exporter

# 2) Phase 1 환경 실행 후, 최초 설정 (.env 생성, MySQL exporter 계정, cron 등록)
#    서비스 점검은 Phase 1 의 읽기 전용 백업 계정(~/.my.cnf)을 사용
(cd ../db_backup_script && docker compose up -d --wait)
./scripts/setup.sh

# 3) 실행
docker compose up -d --wait
#   Grafana      http://localhost:3000  (admin / .env 의 GRAFANA_ADMIN_PASSWORD)
#   Prometheus   http://localhost:9090/alerts
#   Alertmanager http://localhost:9093

# 4) 받은 알림 보기
docker logs -f mon-alert-sink

# 5) 테스트
docker run --rm -v "$PWD/prometheus:/etc/prometheus:ro" --entrypoint promtool \
  prom/prometheus:v3.17.0 test rules /etc/prometheus/tests/alerts_test.yml   # 단위 테스트
./tests/test_monitoring.sh --cpu        # 장애 주입 (약 10분)
sudo ./tests/test_root_alerts.sh        # 디스크·node_exporter (약 6분)
```

> ⚠️ `db_backup_script/cron/mysql-backup.crontab`을 `crontab` 명령으로 다시 등록하면 기존 crontab이 통째로 바뀌어 백업 지표 항목이 사라집니다. 그 뒤에는 `./scripts/setup.sh`를 다시 실행하세요.

## 💡 설계 시 고민한 점

**1. node_exporter는 왜 컨테이너가 아니라 서버에 직접 설치했나?**
실제 서버에서는 패키지로 설치해 systemd로 관리합니다. 컨테이너로 띄우면 호스트 파일시스템을 보여 주려고 마운트를 추가로 해야 하고,
Docker Desktop 환경에서는 Ubuntu가 아니라 Docker 전용 VM이 보입니다.
컨테이너(Prometheus)에서 Ubuntu로는 `host.docker.internal`로 접속합니다(직접 확인한 경로).

**2. 백업 상태는 왜 textfile collector로 내보내나?**
백업은 하루 한 번 실행되고 끝나는 작업이라, 계속 떠 있는 exporter를 따로 만들 이유가 없습니다.
상태 파일을 `.prom` 형식으로 바꿔 node_exporter가 함께 내보내게 하는 것이 일회성 작업(cron job)을 감시하는 일반적인 방법입니다.
같은 이유로 세 상태 파일(`backup_status`, `offsite_status`, `restore_status`)의 키 이름을 통일했습니다.

**3. "백업 실패" 알림만으로 왜 부족한가?**
실패는 스크립트가 **실행돼야** 기록됩니다. cron이 멈추거나, 서버가 꺼져 있거나, 스크립트가 지워지면 아무 기록도 남지 않고 알림도 오지 않습니다.
그래서 "마지막 **성공** 후 26시간 경과"(`BackupTooOld`)를 따로 감시하고, 지표 변환 스크립트 자체가 멈춘 경우(`BackupMetricsStale`)도 감시합니다.

**4. 읽기 전용 파일시스템을 제외한 이유 (실제 오탐)**
스택을 처음 띄우자마자 디스크 100% 알림이 대기 상태가 됐습니다. WSL이 커널 헤더용으로 붙이는 97MB짜리 **읽기 전용** 디스크였습니다.
`node_filesystem_readonly == 0` 조건을 추가하고, 단위 테스트에 이 경우를 넣어 다시 생기지 않게 했습니다.

**5. 알림 규칙을 어떻게 테스트했나?**
- **단위 테스트(`promtool test rules`):** 26시간 경과, 디스크 95%처럼 실제로 만들기 어려운 조건을 가상 시계열로 검증. 울려야 할 때와 조용해야 할 때를 모두 확인하고, 알림 문구까지 비교합니다.
- **장애 주입:** 실제로 서비스를 멈추고, CPU를 채우고, 디스크를 채워서 탐지·알림·해결까지 확인합니다.
- 배운 점: 테스트 데이터를 10분 간격으로 넣었더니, 한 시점 조회가 최근 5분만 보는 규칙(lookback) 때문에 값이 사라져서 `for` 조건이 계속 끊겼습니다.

**6. 해결(resolved) 알림이 항상 약 60초 뒤에 오는 이유**
Alertmanager는 같은 그룹의 변경 사항을 `group_interval`(실습 1분) 단위로 모아서 보냅니다. 해결도 "변경"이라 다음 전송 시점까지 기다립니다.
운영에서는 5분 정도로 늘려 메시지 수를 줄이는 대신, 해결 통보가 그만큼 늦어진다는 trade-off가 있습니다.

**7. MySQL이 살아 있는데 왜 서비스 점검을 따로 하나?**
`mysql_up`은 "MySQL 서버에 접속된다"만 확인합니다. 누군가 실수로 DB를 지우거나 테이블이 깨져도 서버는 멀쩡하므로 아무 알림이 없습니다.
그래서 서비스가 실제로 쓰는 쿼리를 1분마다 **읽기 전용 계정**으로 실행해 봅니다(합성 점검, synthetic check).
처음에는 이 점검이 없었는데, 통합 장애 훈련 시나리오("실수로 DB 삭제")를 준비하다가 **이 장애를 탐지할 수단이 없다**는 것을 발견해서 추가했습니다.

**8. 대시보드를 코드로 관리하는 이유**
UI에서 만든 대시보드는 컨테이너를 지우면 사라지고, 누가 무엇을 바꿨는지 알 수 없습니다.
JSON 파일과 provisioning으로 관리하면 Git으로 변경 이력이 남고, Phase 4(Ansible)에서 그대로 재현할 수 있습니다.

## ✅ 검증 결과 (2026-12-20)

환경: Ubuntu 26.04.1 LTS (WSL2, 32코어) · Prometheus 3.17.0 · Alertmanager 0.35.1 · Grafana 13.4.0 · node_exporter 1.10.2 · mysqld_exporter 0.21.0
원본 출력: [`evidence/`](evidence/)

### 알림 규칙 단위 테스트 — `promtool test rules` 통과 (19개 테스트 그룹, 보안 5개 포함)

백업 실패 즉시 알림, 26시간 경과(25시간에는 조용), 지표 갱신 중단(9분에는 조용), 지표 파일 없음, 백업 크기 급감, 상태 파일 없음,
MySQL 중단(15초 pending → 45초 firing), 서비스 점검 실패, 연결 수 과다, 수집 대상 응답 없음, CPU 90%, 메모리 95%,
디스크 85%/95%(**읽기 전용 100% 디스크와 tmpfs는 제외**), 24시간 내 가득 참 예측

### 장애 주입 테스트

실제로 장애를 일으켜 **탐지(Prometheus firing) → 알림 수신(alert-sink) → 복구 → 해결 알림**까지 확인했습니다. 시간은 장애를 일으킨 시점부터 잰 값입니다.

| 시나리오 | 알림 | 탐지 | 알림 수신 | 복구 후 해결 알림 |
|---|---|---:|---:|---:|
| MySQL 컨테이너 중단 | MySQLDown | 51초 | 61초 | 61초 |
| **서비스 DB 삭제** (MySQL은 정상) | DatabaseCheckFailed | 76초 | 88초 | 57초 |
| mysqld_exporter 중단 | TargetDown (job=mysql) | 79초 | 88초 | 61초 |
| node_exporter 중단 | TargetDown (job=node) | 79초 | 88초 | 61초 |
| 백업 작업 실패 | BackupJobFailed | 9초 | 18초 | 61초 |
| CPU 과부하 (32코어 전부) | HighCPUUsage | 226초 | 235초 | 61초 |
| 디스크 85% (100MB 가상 디스크) | DiskSpaceLow | 88초 | 97초 | - |
| 디스크 95% | DiskSpaceCritical | 82초 | 91초 | 60초 |

추가로 확인한 것:
- **억제 규칙:** 디스크 95%(critical)가 울리자 같은 디스크의 80% 알림(warning)이 Alertmanager에서 `suppressed` 상태로 바뀜
- **서버 장애와 서비스 장애 구분:** DB 삭제 때 `DatabaseCheckFailed`만 울리고 `MySQLDown`은 울리지 않음
- 테스트: `test_monitoring.sh` 15/15, `--cpu` 포함 1차 실행 14/14, `test_root_alerts.sh` 9/9 통과

**탐지 시간 해석**
- 탐지 시간 = 수집 주기(15초) + 규칙 평가 주기(15초) + `for` 지속 조건. 예: MySQLDown은 `for: 30s`라 약 50초.
- TargetDown은 `for: 1m`이라 약 80초. CPU는 2분 평균(`rate[2m]`)이 85%를 넘은 뒤 다시 2분을 기다려서 약 4분.
- 백업 실패는 `for`가 없어서 지표가 갱신되자마자 울림(9초). 운영에서는 지표 변환 cron이 1분 주기라 최대 1분이 더해짐.
- 알림 수신은 탐지 후 약 10초(Alertmanager `group_wait`), 해결 알림은 약 60초(`group_interval`).

### 대시보드

테스트 직후의 최근 1시간 화면입니다. CPU 과부하 테스트(14:40 무렵 100%)와 부하 그래프의 급증·회복이 보입니다.
대시보드 PNG는 `scripts/capture_dashboard.sh`(Grafana 이미지 렌더러)로 만들었습니다.

![대시보드](evidence/2026-12-20_dashboard.png)

### 테스트하면서 발견하고 고친 문제

| 문제 | 원인 | 조치 |
|---|---|---|
| 스택을 띄우자마자 디스크 100% 알림 대기 | WSL 커널 헤더용 **읽기 전용** 디스크가 항상 100% | 규칙에 `node_filesystem_readonly == 0` 추가, 단위 테스트에 해당 경우 추가 |
| 가상 디스크를 97%까지 채워도 알림 없음 | Ubuntu 패키지 node_exporter는 기본값으로 **`/mnt`, `/media`를 수집하지 않음** | 테스트 디스크를 `/srv`로 이동. 실무에서 데이터 디스크를 `/mnt`에 두면 감시되지 않는다는 점 기록 |
| DB를 지워도 어떤 알림도 울리지 않음 | `mysql_up`은 서버 생존만 봄, 모니터링 계정은 업무 DB 권한 없음 | 서비스 점검 쿼리(`db_health_exporter.sh`) + `DatabaseCheckFailed` 추가 |
| 단위 테스트에서 `for` 조건이 계속 끊김 | 테스트 데이터 10분 간격 > 조회 lookback 5분 | 테스트 데이터를 1분 간격으로 |
| Grafana가 시작되지 않음 | Grafana 13은 이미지 렌더러 **기본 토큰을 쓰면 시작 거부** | `.env`의 무작위 토큰(`RENDERER_TOKEN`)을 양쪽에 설정 |
| 대시보드 상태 패널에 지운 디스크·DB가 계속 보임 | 상태 패널이 기간 전체의 마지막 값을 표시 | 상태 패널은 현재 시점 값만 조회(instant query) |
| 실패가 있었는데 테스트 종료 코드가 0 | 정리(trap) 작업의 종료 코드가 덮어씀 | `trap 'rc=$?; cleanup; exit $rc' EXIT` |

## 🔜 다음 단계

- [ ] **통합 장애 복구 훈련 (직접 실습):** 알림으로 장애 탐지 → Phase 1 `restore.sh`로 복구 → 실측 RTO 보고서
- [ ] (개선) Watchdog 알림 + 외부 데드맨 스위치: Prometheus 자체가 죽은 경우 감지
- [ ] (개선) 원격 백업 서버(rest-server)의 `--prometheus` 지표 수집
- [ ] (Phase 3 연계) SSH 로그인 실패 횟수 지표화
