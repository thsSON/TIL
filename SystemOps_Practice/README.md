# SystemOps

**장애와 공격을 직접 일으켜 검증한 Linux 서버 운영 프로젝트**
MySQL 백업·복구 · Prometheus 모니터링 · KISA 기준 보안 점검·하드닝 · Ansible 자동화

> 설정했다고 끝내지 않고, 실제로 DB를 지우고·서비스를 멈추고·공격을 시도해서 **동작한다는 것을 테스트로 증명**하는 것을 목표로 했습니다.
> 실습 환경: Windows 11 + WSL2 Ubuntu 26.04 LTS + Docker. 모든 수치는 이 환경에서 측정했고, 원본 기록은 각 폴더의 `evidence/`에 있습니다.

## 결과 한눈에 보기

| 영역 | 증명한 것 | 수치 |
|---|---|---|
| **백업·복구** | 백업을 매일 임시 서버에 복원해 원본과 비교, 손상 백업 감지 | 손상 유형 6종 모두 감지 · 복원 검증 약 9초 |
| | 랜섬웨어 대비 원격 백업 (append-only) | 운영 서버의 삭제 시도 403 거부 |
| **모니터링** | 실제 장애를 일으켜 탐지·알림·해결까지 측정 | 장애 8종 · DB 삭제 76초 탐지 |
| | 알림 규칙 단위 테스트 | 19개 그룹 통과 |
| **보안** | KISA 기준 49개 항목 점검 → 하드닝 | 취약 20 → **0** (양호율 54.5% → 100%) |
| | 외부 공격자를 만들어 공격 시나리오 검증 | 23/23 통과 · 무차별 대입 1초 내 차단 |
| **자동화** | 새 서버를 명령 하나로 위 상태까지 구성 | **153초** · 재실행 시 변경 0 (멱등성) |
| **코드 품질** | ansible-lint(production) · yamllint · shellcheck · promtool | 지적 0건 · GitHub Actions CI |

## 구성

```mermaid
flowchart LR
    subgraph server["DB 서버 (Ubuntu)"]
        direction TB
        DB[("MySQL")]
        BK["backup.sh<br/>매일 02:00"]
        RT["restore_test.sh<br/>임시 MySQL 복원·비교"]
        NE["node_exporter<br/>+ 백업·서비스·보안 지표"]
        SEC["하드닝<br/>SSH·PAM·ufw·fail2ban·AIDE"]
        DB --> BK --> RT
    end

    OFF[("원격 백업 서버<br/>restic · append-only")]
    PROM["Prometheus<br/>알림 규칙 23개"]
    AM["Alertmanager<br/>묶기·억제"]
    GF["Grafana<br/>대시보드"]
    ANS["Ansible<br/>역할 6개"]

    BK -- "암호화 전송" --> OFF
    NE --> PROM --> AM
    PROM --> GF
    ANS -. "새 서버 구성 + 보안 점검 관문" .-> server
    ANS -. "수집 대상 자동 등록" .-> PROM
```

## 단계별 구성

| Phase | 폴더 | 내용 | 테스트 |
|---|---|---|---|
| 1 | [`db_backup_script/`](db_backup_script/) | 백업(검증·보관 정책·알림), 복원 테스트, 원격 백업(restic), 장애 복구 스크립트 | 백업 23 · 복원 9 · 원격·복구 19 |
| 2 | [`monitoring/`](monitoring/) | Prometheus·Alertmanager·Grafana, 백업·서비스 점검 지표, 장애 주입 테스트 | 단위 19그룹 · 장애 주입 15+9 |
| 3 | [`security_hardening/`](security_hardening/) | KISA 기준 점검 스크립트, 하드닝(백업·dry-run·롤백), 공격 시나리오 테스트 | 공격 23 |
| 4 | [`ansible/`](ansible/) | Phase 1~3을 새 서버에 재현하는 역할 6개, 정책 준수 관문, 재현성 테스트 | 재현성 4/4 |

각 폴더의 README에 설계 이유, 검증 결과, 테스트하면서 발견하고 고친 문제가 있고, `INTERVIEW.md`에 예상 질문과 답을 정리했습니다.
전체 계획과 진행 현황은 [`ROADMAP.md`](ROADMAP.md)를 참고하세요.

## 테스트하면서 발견하고 고친 문제 (일부)

검증 과정에서 발견한 문제가 이 프로젝트에서 가장 의미 있는 결과였습니다.

- **모니터링 사각지대:** MySQL 생존 지표만으로는 "서버는 정상인데 DB가 삭제된" 장애를 잡지 못함 → 서비스 점검 쿼리 추가 ([monitoring](monitoring/README.md))
- **백업 접속 정보 버그:** 잘못된 비밀번호 파일을 줘도 백업이 성공함. `--defaults-extra-file`이 `~/.my.cnf`를 함께 읽어 다른 계정으로 접속 ([db_backup_script](db_backup_script/README.md))
- **복원 검증의 한계:** 행 수 비교로는 조용히 반올림된 값을 못 잡음 → 재덤프 비교로 변경 ([db_backup_script](db_backup_script/README.md))
- **설정 파일과 실제 값의 차이:** 설정 파일에 없던 umask가 실제로는 0002(그룹 쓰기 허용) ([security_hardening](security_hardening/README.md))
- **자동화 중 SSH 접속 거부:** OpenSSH 9.8+ `PerSourcePenalties`가 포트 확인용 접속을 벌점 처리 ([ansible](ansible/README.md))
- **최신 버전 변화:** MySQL 8.4 인증 방식, Ubuntu 26.04의 sudo-rs, ssh.socket 포트 전환, Grafana 13 렌더러 토큰

## 기술 스택

| 분류 | 사용 |
|---|---|
| OS·런타임 | Ubuntu 26.04 LTS (WSL2), Docker, systemd |
| DB·백업 | MySQL 8.0/8.4, mysqldump, restic + rest-server |
| 모니터링 | Prometheus 3.17, Alertmanager 0.35, Grafana 13.4, node_exporter, mysqld_exporter |
| 보안 | OpenSSH 10, ufw, fail2ban, PAM(pwquality·faillock·wheel), AIDE |
| 자동화·품질 | Ansible 2.20, Bash, Python, ansible-lint, yamllint, shellcheck, promtool, GitHub Actions |

## 실행 순서

```bash
# Phase 1: 실습 DB + 원격 백업 서버
cd db_backup_script && docker compose up -d --wait && ./tests/test_backup.sh

# Phase 2: 모니터링 스택
cd ../monitoring && ./scripts/setup.sh && docker compose up -d --wait && ./tests/test_monitoring.sh

# Phase 3: 보안 점검 → 하드닝 → 재점검 → 공격 테스트 (root)
cd ../security_hardening
sudo ./audit/kisa_audit.sh && sudo ./harden/harden.sh --dry-run
sudo ./harden/harden.sh && sudo ./audit/kisa_audit.sh && sudo ./tests/test_security.sh

# Phase 4: 새 서버를 처음부터 구성하고 재현성 검증
cd ../ansible && ./tests/test_provision.sh
```

자세한 준비 과정(접속 정보 파일, 비밀번호 생성 등)은 각 폴더의 README를 참고하세요.

## 한계와 다음 단계

- **실습 환경입니다.** 원격 백업 서버와 "새 서버"는 같은 PC의 컨테이너입니다. 실제 환경에서는 다른 서버·장소에 둡니다.
- **WSL에서는 auditd를 쓸 수 없어** 규칙 파일만 작성했고(미검증), 파일 변조 탐지는 AIDE로 대신했습니다.
- 남은 일: 통합 장애 복구 훈련(실측 RTO), binlog 기반 특정 시점 복구, 선택 영역(메일·네트워크·AD/VDI)
