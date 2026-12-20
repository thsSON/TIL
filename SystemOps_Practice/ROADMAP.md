# 🗺️ SystemOps Practice 로드맵

> **목표 직무:** IT·보안 (전사 IT 인프라 운영)
> **작성일:** 2026-12-20 · **개정:** 2026-12-20 (범위를 4개 핵심 영역으로 좁히고 Claude Code와 역할 분담)

---

## 1. 목표 직무 요구사항

| 구분 | 내용 |
|---|---|
| 주요 업무 | 전사 IT 인프라(서버, 네트워크, VDI 등) 아키텍처 기획 및 운영 |
| | 사내 메일 시스템 운영 및 모니터링 |
| | 보안, 백업 시스템 운영 및 모니터링 |
| 자격 요건 | 관련 자격증 보유자 (정보처리기사, CCNA 등) |
| | 커뮤니케이션 능력 우수자 |
| | 최신 IT 트렌드에 관심이 많고, 새로운 기술 도입에 주도적인 분 |
| 우대 사항 | **서버 및 보안, 백업 시스템 경험자** |

---

## 2. 기본 방향

### 2-1. 범위: 깊게 4개, 가볍게 나머지

| 구분 | 영역 | 수준 |
|---|---|---|
| **핵심 (우선)** | ① 백업 → ② 모니터링 → ③ 보안 → ④ Ansible 자동화 | 깊게. 실행 로그, 화면, 복구 시간 같은 **증거**까지 남김 |
| 선택 (여유 시) | 메일 · 네트워크 · AD/VDI | 가볍게. Linux/Docker 대체안으로 "구성해 봤고 원리를 설명할 수 있다" 수준 |

**이유:** 우대 사항(서버·보안·백업)을 직접 설명할 수 있을 만큼 깊게 다루는 편이, 7개 영역을 얕게 다루는 것보다 면접에서 유리합니다.

### 2-2. 역할 분담

구현은 Claude Code가 최대한 맡고, 본인 개입은 **실행 확인과 이해**로 최소화합니다.

| 작업 | Claude Code | 본인 |
|---|:---:|:---:|
| 실습 환경 준비 (WSL Ubuntu, Docker 설치, 디스크 확보) | – | ✅ 최초 1회 |
| 코드, 설정, 테스트 스크립트 작성 및 실행 | ✅ | – |
| README와 문서 초안 작성 | ✅ | 검토 |
| 장애 시나리오 실습 | 시나리오 스크립트 작성 | ✅ **직접 1회 실행**하고 결과 확인 (Phase당 약 30분) |
| 학습 | Phase마다 **면접 예상 질문 10개와 답변** 문서 작성 | ✅ 읽고 본인 말로 답할 수 있는지 확인 |

> ⚠️ 포트폴리오의 목적은 "운영 경험"을 증명하는 것입니다. 각 Phase는 **본인이 장애 실습을 직접 실행하고, 면접 질문에 답할 수 있어야** 완료로 봅니다.

### 2-3. 실습 환경

- Windows 11 + **WSL2 Ubuntu + Docker** (모든 실습을 컨테이너로 구성)
- 하드웨어: RAM 16GB / 32스레드 (충분함) · 디스크 여유 **60GB 이상 권장** (확보 완료: 62GB)

---

## 3. 현재 상태 (2026-12-20 기준)

| 항목 | 상태 | 비고 |
|---|---|---|
| `db_backup_script/backup.sh` | 구현 완료 | 실제 MySQL에서 실행·장애 테스트 완료 (2026-12-20) |
| `db_backup_script/docker-compose.yml` | 실행 확인 완료 | 호스트 포트 3307 |
| `db_backup_script_learning/01_basics/` | 체크리스트 1/5 | Shell 기본 문법 학습이 스크립트 구현보다 뒤처져 있음 |
| WSL 배포판 / Docker | 설치 완료 | Ubuntu 26.04.1 LTS + Docker Desktop |

**가장 큰 과제:** 코드는 있지만 실행 증거가 없습니다.

---

## 4. 구성도 (핵심 4개 영역)

실습 환경: WSL2 Ubuntu + Docker

```
① 백업      [MySQL 운영 DB] ─backup.sh─▶ [로컬 백업] ─offsite.sh(restic)─▶ [원격 백업 서버 rest-server]
                                              └─restore_test.sh─▶ [임시 MySQL에 복원·검증]
② 모니터링  [exporters + 백업 상태 파일] ─▶ [Prometheus] ─▶ [Grafana / Alertmanager]
③ 보안      보안 점검 스크립트 · SSH 하드닝 · fail2ban · auditd · (Wazuh)
④ 자동화    Ansible로 ①~③ 구성을 코드로 재현
```

---

## 5. 단계별 실행 계획

### Phase 0. 실습 환경 준비 (본인, 1일)

- [x] WSL 업데이트(3.0.5) 및 Ubuntu 26.04.1 LTS 설치, 일반 사용자 계정 생성
- [x] Docker Desktop 설치 (사용자별 설치, WSL 2 백엔드) 및 Ubuntu 연동
- [x] 디스크 여유 공간 60GB 이상 확보 (62GB)
- [x] 확인: WSL에서 `docker run hello-world` 성공 (2026-12-20)

### Phase 1. 백업 시스템 운영 수준으로 완성 ⭐ (1~2주)
📁 `db_backup_script/`

- [x] `backup.sh` 구현
  - [x] `mysqldump --single-transaction --routines --triggers` + gzip
  - [x] `set -euo pipefail`로 오류가 나면 즉시 중단
  - [x] 접속 정보는 `~/.my.cnf`(권한 600)로 분리하고 스크립트에 비밀번호를 쓰지 않기
  - [x] sha256 체크섬 생성
  - [x] 로그 기록 (시작/종료 시각, 파일 크기, 결과)
- [x] 보관 정책: 일간 7개 / 주간 4개 / 월간 3개
- [x] 실패 알림 (Slack Webhook)
- [x] **실제 실행 검증**: `docker compose up` → `backup.sh` 실행 → 로그 기록 (`evidence/`)
- [x] 장애 시나리오 자동 테스트 `tests/test_backup.sh` 23/23 통과 (이 과정에서 접속 정보 파일 버그 발견·수정)
- [x] 3-2-1 백업 원칙
  - [x] restic으로 원격 백업 서버(rest-server)에 전송 (`offsite.sh`)
    - MinIO는 무료 Docker 이미지 배포가 중단되어 restic rest-server로 변경
  - [x] restic 자체 암호화 적용 (클라이언트에서 암호화 후 전송)
  - [x] append-only 모드로 랜섬웨어 대비: 운영 서버는 원격 백업 삭제 불가 (403 확인)
  - [x] 오래된 스냅샷 정리·전체 데이터 검사는 백업 서버 쪽에서만 (`offsite_prune.sh`)
- [x] 장애 복구 스크립트 `restore.sh` (로컬 / 원격 `-o`, 안전 백업, 확인 질문) + `tests/test_offsite_restore.sh` 19/19 통과
- [x] **복원 테스트 자동화 (`restore_test.sh`)**
  - [x] Docker로 띄운 임시 MySQL에 복원
  - [x] 복원한 DB를 다시 덤프해 원본 백업과 비교 + 테이블별 행 수 리포트
  - [x] 손상 백업 감지 테스트 `tests/test_restore.sh` 9/9 통과
- [x] crontab 등록 및 실행 결과 확인 (매일 02:00 백업, 02:30 복원 테스트)
- [x] 장애 시나리오 정의 및 절차서 작성: `db_backup_script/docs/DR_DRILL.md`
  - 실제 훈련(DB 삭제 → 복구)은 **Phase 2 이후 모니터링과 묶어서** 진행 (알림으로 탐지 → 복구까지 전체 RTO 측정)

  | 장애 시나리오 | 검증 내용 |
  |---|---|
  | DB 삭제 | 백업으로 복원, 소요 시간 측정 (**본인이 직접 실습**) |
  | 백업 파일 손상 | 체크섬·gzip 검사로 감지 ✅ (자동 테스트) |
  | 백업 저장소 연결 실패 | 오류 감지와 알림 ✅ (자동 테스트, 15초 안에 판정) |
  | 디스크 공간 부족 | 사전 점검 후 중단, 알림 ✅ (자동 테스트) |

- [x] RPO/RTO 목표 정의 (RPO 24시간, RTO 30분)
- [ ] RPO/RTO 실측 → Phase 2 통합 장애 훈련에서
- [x] 면접 예상 질문 문서 `db_backup_script/INTERVIEW.md`
- [ ] **본인:** `INTERVIEW.md`를 읽고 답을 가린 채 본인 말로 설명할 수 있는지 확인 (Phase 2 진행 중에)
- [ ] (심화) binlog 기반 특정 시점 복구(PITR) 실습

**산출물:** 스크립트, docker-compose, 테스트와 실행 증거, 장애 복구 절차서, 면접 질문 문서
(장애 복구 보고서는 Phase 2 통합 훈련에서 작성)

### Phase 2. 모니터링 (1~2주)
📁 `monitoring/`

- [x] Prometheus + Grafana + Alertmanager (Docker Compose, 모든 포트 127.0.0.1)
  - Docker로 구성하기 쉽고 대시보드를 코드(JSON)로 관리할 수 있어 선택. Zabbix는 `INTERVIEW.md`에 비교 정리
- [x] 서버 지표 수집: node_exporter를 서버에 직접 설치 (systemd, 실제 서버와 같은 방식)
- [x] MySQL 지표 수집: mysqld_exporter + 최소 권한 전용 계정 (업무 DB 접근 불가)
- [x] 백업 성공/실패, 마지막 성공 시각, 크기를 지표로 추가 (상태 파일 → textfile collector)
- [x] **서비스 점검 쿼리** 추가: MySQL은 살아 있어도 DB 삭제 등으로 서비스가 안 되는 경우 탐지 (훈련 준비 중 빈틈 발견)
- [x] 알림 규칙 15개 (서버 6, MySQL 3, 백업 6) + 억제 규칙 3개
- [x] 알림 규칙 단위 테스트 `promtool test rules` 14개 그룹 통과
- [x] 장애 실습 (자동 테스트): MySQL 중단, DB 삭제, exporter 중단, node_exporter 중단, 백업 실패, CPU 과부하, 디스크 85%·95% → 탐지·알림·해결까지 시간 측정
  - 발견해서 고친 문제: 읽기 전용 디스크 오탐, `/mnt` 미수집, Grafana 13 렌더러 토큰, 상태 패널 표시 등
- [x] 대시보드 화면 캡처 (`monitoring/evidence/`)
- [x] 면접 예상 질문 `monitoring/INTERVIEW.md`
- [ ] **본인:** Phase 1·2 `INTERVIEW.md` 읽고 본인 말로 설명할 수 있는지 확인
- [ ] ⭐ **통합 장애 복구 훈련 (본인 직접, Phase 1 훈련 포함)**
  - [x] Claude: `DR_DRILL.md`에 알림 단계 추가 (DB 삭제 → `DatabaseCheckFailed` 알림 수신 → 복구)
  - [ ] 훈련 A: 운영 DB 삭제 → 알림으로 탐지 → `restore.sh` 복구 → 실측 RTO·데이터 손실(RPO) 기록
  - [ ] 훈련 B (선택): 로컬 백업 디스크 유실 → 원격 백업으로 복구 (`restore.sh -o`)
  - [ ] 장애 보고서 작성: `docs/reports/` ([템플릿](docs/incident_report_template.md))

### Phase 3. 보안 운영 (2주)
📁 `security_hardening/`

- [x] KISA 「주요정보통신기반시설 기술적 취약점 분석·평가 가이드」 Unix 서버 항목 자동 점검 (`audit/kisa_audit.sh`, 49개 항목)
  - [x] 계정 관리, 파일·디렉토리 권한, 서비스 관리, 패치, 로그 관리 + SSH·무결성 추가 항목(EX)
  - [x] 양호 / 취약 / 수동 / 예외 / 해당없음 판정, HTML 리포트, 이전 점검과 비교
  - [x] 예외(위험 수용) 관리: 사유·승인자·기한, 기한 지나면 다시 취약
  - [x] 결과: 취약 20 → 0, 양호율 54.5% → 100%
- [x] 하드닝 스크립트 (`harden/harden.sh`): 백업, `--dry-run`, `--rollback`, 문법 검사 후 적용
- [x] SSH 하드닝: 키 인증만, root 로그인 차단, 포트 2222, 허용 그룹, 경고 배너
- [x] 계정 정책: 복잡성(pwquality), 5회 실패 잠금(faillock), su 제한(pam_wheel), 사용 기간, 세션 타임아웃, umask
- [x] fail2ban 설정 및 무차별 대입 공격 차단 테스트 (4회 시도 → 1초 만에 차단)
- [x] 방화벽 정책 (ufw 기본 차단, SSH만 허용) + Docker·모니터링 영향 없음 확인
- [~] auditd: WSL 에서는 커널 감사 기능을 켤 수 없음 → 규칙 파일만 작성(미검증), **AIDE 무결성 점검 + sudo 로그**로 대체
- [x] 공격 시나리오 테스트 (`tests/test_security.sh`, 외부 공격자 = network namespace) 23/23 통과
- [x] 모니터링 연동: 보안 지표 + 알림 규칙 8개 + 단위 테스트 + 대시보드 보안 영역
- [x] 면접 예상 질문 `security_hardening/INTERVIEW.md`
- [ ] (선택) Wazuh로 로그를 모으고 이상 징후 탐지 (SIEM 기초)
- [ ] **본인:** `INTERVIEW.md` 읽고 본인 말로 설명할 수 있는지 확인

### Phase 4. 인프라 자동화 (1~2주)
📁 `ansible/`

- [x] Ansible 인벤토리 및 역할 6개 (common, mysql, backup, monitoring_agent, hardening, security_audit)
  - Phase 1~3 스크립트·설정 파일은 복사하지 않고 원본을 배포 (한 곳만 고치면 양쪽 반영)
- [x] Phase 1~3 구성을 플레이북으로 재현: 새 서버(systemd 컨테이너)를 처음부터 구성 **약 2분 30초**
- [x] 멱등성: 2차 실행 `changed=0`
- [x] 정책 준수 관문: 구성 후 보안 점검에서 취약 1건이라도 있으면 플레이북 실패
- [x] 모니터링 자동 등록: Prometheus file_sd (서버 추가 시 재시작 없이 수집)
- [x] 검증 플레이북 `verify.yml`: SSH·서비스·방화벽·백업·복구·모니터링·보안 점검
- [x] 재현성 테스트 `tests/test_provision.sh` (새로 만들기 → 구성 → 재실행 → 검증)
- [x] 정적 검사: ansible-lint `production` 프로필, yamllint, shellcheck(전체 스크립트 0건), promtool
- [x] GitHub Actions 워크플로 (`.github/workflows/systemops-ci.yml`) — 원격 저장소 연결 후 동작
- [x] 면접 예상 질문 `ansible/INTERVIEW.md`
- [ ] **본인:** `INTERVIEW.md` 읽고 본인 말로 설명할 수 있는지 확인

---

## 6. 선택 영역 (핵심 4개 완료 후, 여유 시)

공고의 "주요 업무"에 있는 항목이므로 완전히 빼지 않고, Claude Code가 혼자 구현·테스트할 수 있는 **Linux/Docker 대체안**으로 가볍게 진행합니다.

| 영역 | 원래 계획 | 대체안 | 빠지는 것 |
|---|---|---|---|
| 메일 📁 `mail_server/` | Postfix/Dovecot, Let's Encrypt, SPF/DKIM/DMARC | Postfix + Dovecot + Rspamd + **내부 DNS 컨테이너**, 내부 CA로 TLS. 발송/수신, DKIM 서명, SPF 판정 자동 테스트 | 공인 도메인 기반 실제 인증 검증 |
| 네트워크 📁 `network_lab/` | Packet Tracer/GNS3, OPNsense | **containerlab + FRRouting**(OSPF), Linux VLAN, nftables 방화벽, dnsmasq DNS/DHCP | Cisco IOS 실습 (CCNA는 Packet Tracer로 본인이 따로 공부) |
| AD 📁 `ad_vdi/` | Windows Server AD, GPO | **Samba AD DC**: 도메인, OU, 사용자·그룹, LDAP/Kerberos 인증 | Windows PC에 GPO 적용 검증 |
| VDI 📁 `ad_vdi/` | Guacamole 또는 RDS | **Guacamole + Linux 데스크톱 컨테이너(xrdp)** + Samba AD 계정 로그인 | Windows RDS |

> 제외 이유: 관리자 권한, 디스크 공간(Windows Server VM은 20~30GB), Cisco 이미지 라이선스, 공인 도메인 문제로 Claude Code가 혼자 구현·테스트할 수 없음

---

## 7. 자격증 계획

| 자격증 | 연계 Phase | 목표 시기 |
|---|---|---|
| 정보처리기사 | 전반 (OS, 네트워크, DB, 보안) | 다음 정기 시험 회차 |
| CCNA | 선택 영역(네트워크) + Packet Tracer 개인 학습 | 핵심 4개 영역 완료 후 |
| (선택) 리눅스마스터 1급 / RHCSA | Phase 1~3 | 이후 |

---

## 8. 프로젝트 문서 작성 규칙

모든 프로젝트 README는 아래 구조를 따릅니다. 커뮤니케이션·문서화 능력을 보여주는 근거가 됩니다.

```
1. 배경 / 문제 정의    - 왜 필요한가
2. 아키텍처           - 구성도
3. 구현              - 핵심 코드와 설정 설명
4. 검증              - 테스트 방법, 실행 결과 화면
5. 장애 시나리오       - 장애 상황 가정, 대응 절차, 소요 시간
6. 트러블슈팅         - 겪은 문제, 원인, 해결
7. 회고              - 배운 점, 개선할 점
```

추가 규칙:
- [ ] "구축 완료"라고 쓰는 대신 **실행 로그, 장애 전후 화면, 복구 시간, 점검 결과**를 증거로 남기기
- [ ] Phase마다 `INTERVIEW.md`(면접 예상 질문 10개와 답변) 작성
- [ ] 비밀번호·키·`.env` 파일은 커밋하지 않기 (`.gitignore` 작성)
- [ ] 작업 단위별로 커밋하고 GitHub에 push하기
- [ ] 운영 매뉴얼과 장애 보고서 템플릿을 `docs/`에 정리

---

## 9. 목표 디렉토리 구조

```
SystemOps_Practice/
├── ROADMAP.md                  # 이 문서
├── db_backup_script/           # Phase 1
├── db_backup_script_learning/  # Phase 1 학습 기록
├── monitoring/                 # Phase 2
├── security_hardening/         # Phase 3
├── ansible/                    # Phase 4
├── docs/                       # 운영 매뉴얼, 장애 보고서 템플릿
│
│   # 선택 영역 (여유 시)
├── mail_server/
├── network_lab/
└── ad_vdi/
```

---

## 10. 진행 현황

| Phase | 주제 | 구분 | 상태 | 시작 | 완료 |
|---|---|---|:---:|---|---|
| 0 | 실습 환경 준비 | 핵심 | 🟢 완료 | 2026-12-20 | 2026-12-20 |
| 1 | 백업 시스템 | 핵심 | 🟢 구현 완료 (복구 훈련은 Phase 2로 이동, 면접 질문 확인 남음) | 2026-12-20 | 2026-12-20 |
| 2 | 모니터링 + 통합 장애 훈련 | 핵심 | 🟢 구현 완료 (**본인 통합 장애 훈련·면접 질문 확인 남음**) | 2026-12-20 | 2026-12-20 |
| 3 | 보안 운영 | 핵심 | 🟢 구현 완료 (면접 질문 확인 남음, Wazuh 선택) | 2026-12-20 | 2026-12-20 |
| 4 | 인프라 자동화 | 핵심 | 🟢 구현 완료 (면접 질문 확인 남음) | 2026-12-20 | 2026-12-20 |
| – | 메일 | 선택 | ⚪ 대기 | | |
| – | 네트워크 | 선택 | ⚪ 대기 | | |
| – | AD & VDI | 선택 | ⚪ 대기 | | |
