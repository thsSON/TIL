# ⚙️ 인프라 자동화 (Ansible)

> SystemOps Practice **Phase 4** · 전체 계획은 [ROADMAP.md](../ROADMAP.md)를 참고하세요.

## 📌 목적

Phase 1~3에서 손으로(스크립트로) 만든 서버를 **명령 하나로, 몇 번이든 똑같이** 다시 만들 수 있게 합니다.

- SSH와 관리 계정만 있는 **새 서버**를 백업·모니터링·보안이 갖춰진 DB 서버로 구성한다
- 다시 실행해도 아무것도 바뀌지 않는다 (**멱등성**)
- 구성이 끝나면 **보안 기준을 지키는지 자동으로 확인**하고, 어기면 실패한다
- 새 서버는 **모니터링에 자동으로 등록**된다

## 🏗️ 구성

```
 [컨트롤러: WSL Ubuntu]                                  [새 서버: srv-new]
   ./run.sh site.yml  ──── SSH (하드닝 전 22 → 후 2222) ──▶  Ubuntu 26.04 + systemd (컨테이너)
     │                                                       ① common          패키지·보안 패치·시간대·자동 업데이트
     │                                                       ② mysql           MySQL 8.4, 로컬만 접속, 백업 계정(읽기 전용)
     │                                                       ③ backup          Phase 1 스크립트, 전용 계정, cron, 최초 백업
     │                                                       ④ monitoring_agent node_exporter + Phase 2·3 지표 스크립트
     │                                                       ⑤ hardening       Phase 3 설정 (SSH·PAM·ufw·fail2ban·AIDE…)
     │                                                       ⑥ security_audit  점검 실행 → 취약 1건이라도 있으면 실패
     │
     └─ monitoring/prometheus/targets/srv-new.yml 생성 ──▶ [Prometheus] file_sd 로 자동 수집
```

**스크립트는 복사하지 않고 원본을 배포합니다.** 백업·지표·점검 스크립트와 하드닝 설정 파일은 Phase 1~3 폴더의 원본을 그대로 씁니다.
그래서 이미 테스트한 코드를 쓰고, 한 곳만 고치면 수동 실행과 자동 배포 양쪽에 반영됩니다.

## 📁 파일

```
ansible/
├── ansible.cfg / run.sh        # run.sh: ANSIBLE_CONFIG 를 명시하는 실행 래퍼 (아래 설계 1번)
├── site.yml                    # 전체 구성
├── verify.yml                  # 실제 동작 검증
├── inventory/
│   ├── lab/                    # 실습 서버 1대 + 변수
│   └── production.example.yml  # 운영 인벤토리 예시
├── roles/{common,mysql,backup,monitoring_agent,hardening,security_audit}
├── lab/                        # 실습용 "새 서버" (systemd 컨테이너): lab.sh up|down|reset
├── tests/test_provision.sh     # 재현성 테스트: 새로 만들기 → 구성 → 재실행(멱등성) → 검증
├── .ansible-lint / .yamllint
├── evidence/                   # 실행 기록
└── INTERVIEW.md
```
CI: 저장소 루트의 `.github/workflows/systemops-ci.yml` (ansible-lint, yamllint, shellcheck, promtool)

## 🧪 실행 방법

```bash
sudo apt install ansible ansible-lint yamllint
ansible-galaxy collection install -r requirements.yml   # Ubuntu 패키지에는 이미 포함

./lab/lab.sh up                 # 실습용 새 서버 생성 (Phase 2 모니터링 스택이 먼저 떠 있어야 함)
./run.sh site.yml --check       # 바뀔 내용 미리 보기
./run.sh site.yml               # 구성
./run.sh verify.yml             # 동작 검증
./tests/test_provision.sh       # 처음부터 재현성 테스트 (약 4분)

# 운영: 인벤토리를 바꿔서
./run.sh -i inventory/production.yml site.yml --limit db01.example.internal
```

## ✅ 검증 결과 (2026-12-20)

환경: ansible-core 2.20.1 · ansible-lint 26.1.1 · 대상 Ubuntu 26.04.1 (systemd 컨테이너) · 원본: [`evidence/`](evidence/)

### 재현성 테스트 — `tests/test_provision.sh` 4/4 통과

| 단계 | 결과 |
|---|---|
| ① 새 서버 생성 (`lab.sh reset`) | systemd·SSH·관리 계정(ops)만 있는 상태 |
| ② `site.yml` 1차 (처음부터) | **153초**, ok=71 · changed=55 · failed=0 |
| ③ `site.yml` 2차 (멱등성) | 39초, **changed=0** |
| ④ `verify.yml` (동작 검증) | 통과 (아래 항목) |
| 새 서버를 모니터링에 붙인 뒤 알림 | 0건 (오탐 없음) |

1차 구성 시간의 대부분은 패키지 설치입니다 (보안 패키지 34초, MySQL 26초, 업그레이드 18초).

**`verify.yml`이 확인하는 것:** 하드닝된 포트로 키 로그인, 서버에서 22번 미대기, `sshd -T`(root·비밀번호 로그인 금지, 허용 그룹),
필수 서비스 5개 실행, 방화벽(SSH 제한 허용 + 모니터링 대역만 9100), 백업 실행·체크섬, **hr DB 삭제 → restore.sh 복구 → 행 수 확인**,
Prometheus 가 새 서버를 수집(`up == 1`)하고 백업·서비스 점검·방화벽·보안 점검 지표가 도착, 보안 점검 취약 0건

### 정적 검사

| 도구 | 결과 |
|---|---|
| ansible-lint (`production` 프로필) | 통과 (site.yml, verify.yml, 역할 6개) |
| yamllint | 0건 |
| shellcheck (프로젝트 전체 스크립트 27개) | 0건 (이번에 8건 수정) |
| promtool 알림 규칙 단위 테스트 | 19개 그룹 통과 |

### 자동화하면서 발견하고 고친 문제

| 문제 | 원인 | 조치 |
|---|---|---|
| 컨테이너 systemd 가 바로 종료 | Docker Desktop(cgroup v2)에서 호스트 cgroup 공유 방식 미동작 | 컨테이너 전용 cgroup |
| SSH 키 사용 거부 | 개인 키를 `/mnt/c`(권한 777로 보임)에 둠 | 개인 키는 Linux 홈(`~/.ssh`) |
| `ansible.cfg` 무시됨 | world-writable 디렉토리의 설정 파일은 보안상 무시 | `run.sh`에서 `ANSIBLE_CONFIG` 명시 |
| MySQL 계정 생성 실패 | MySQL 8.4 는 `mysql_native_password` 기본 비활성 | `caching_sha2_password` + 생성 시에만 비밀번호 설정 |
| `'ansible_managed' is undefined` | ansible-core 2.20 은 template 안에서만 정의 | copy 내용에는 고정 문구 |
| 포트를 바꿨는데 22 번이 계속 열림 | `ssh.service`가 소켓을 넘겨받아 계속 대기 | 핸들러: 서비스 중지 → 소켓 재시작 |
| 포트 확인 직후 SSH 접속 거부 | **OpenSSH 9.8+ `PerSourcePenalties`**: 배너만 읽고 끊는 확인이 벌점 대상 | 실제 키 로그인으로 포트 판정 |
| 2차 실행에서 AIDE 변경 탐지 | ufw 모듈이 같은 내용으로 파일을 다시 씀 (수정 시각만 변경) | ufw 파일만 내용·권한 기준으로 감시 |
| 새 서버에 "상태 파일 없음" 오탐 | 지표 스크립트가 원격 백업·복원 테스트를 모든 서버에 가정 | 서버별 운영 작업만 지표로(`BACKUP_TYPES`) |
| AIDE 알림에 서버 이름 없음 | 규칙이 `sum()`으로 전체 서버를 합산 | `sum by (instance)` + 단위 테스트에 서버 2대 |
| YAML 해석 실패 | 작업 이름 안의 `대응: rsyslog` (콜론+공백) | lint 로 발견, 이름 수정 |

### 변경 승인 시연 (AIDE)

Ansible 이 cron 파일을 바꾸자 `FileIntegrityChanged` 알림 → 플레이북이 바뀐 파일을 보여 줌
(`f > ... mci.H : /etc/cron.d/monitoring-exporters`) → `-e security_audit_aide_accept_changes=true` 로 승인 → 기준 DB 갱신·승인 기록 → 알림 해결
([`evidence/2026-12-20_aide_accept.txt`](evidence/2026-12-20_aide_accept.txt))

## 💡 설계 시 고민한 점

**1. 원본 스크립트를 그대로 배포한다**
역할 안에 스크립트 복사본을 두면 수동 실행용과 배포용이 어긋납니다. Phase 1~3의 테스트를 통과한 원본 파일을 `copy`로 배포하고,
템플릿이 필요한 값(SSH 포트 등)만 치환했습니다.

**2. 구성 결과를 "보안 기준"으로 검증하는 관문**
마지막 역할이 Phase 3 점검을 실행해 취약 항목이 있으면 플레이북을 실패시킵니다. 누군가 역할을 고쳐 보안 설정이 빠지면 바로 드러납니다.

**3. SSH 포트를 바꾸는 하드닝**
Ansible 자신이 SSH 로 접속 중이라, 핸들러로 SSH 를 재시작한 직후 `ansible_port`를 바꾸고 `reset_connection`으로 다시 접속합니다.
다음 실행 때는 하드닝된 포트로 실제 로그인이 되는지 먼저 시도해서 접속 포트를 고릅니다(배너 확인은 PerSourcePenalties 때문에 쓰지 않음).

**4. 테스트 서버는 컨테이너, 하지만 systemd 까지**
새 WSL 배포판은 지금 서버와 네트워크 namespace 를 공유해 방화벽 규칙이 섞입니다. systemd 가 PID 1 로 도는 컨테이너는
자기 네트워크를 가져 ufw·fail2ban 을 독립적으로 시험할 수 있고, `lab.sh reset`으로 언제든 새 서버로 되돌릴 수 있습니다.

**5. 비밀 값**
실습은 서버별 무작위 비밀번호를 `credentials/`(git 제외)에 저장하고, 운영은 `ansible-vault`를 씁니다.
`no_log`로 출력을 숨기되, 디버깅할 때만 `-e show_secrets=true`로 끌 수 있게 했습니다.

**6. AIDE 와 구성 관리의 공존**
Ansible 의 변경도 AIDE 에는 "변경"입니다. 새 서버는 구성이 끝난 뒤 기준 DB 를 만들고, 기존 서버는 변경 목록만 보여 준 뒤
운영자가 승인 옵션을 줄 때만 갱신합니다. 자동으로 갱신하면 침해로 생긴 변경까지 덮어쓸 수 있습니다.


## 🔜 다음 단계

- [ ] 실제 VM(Proxmox·클라우드)에서 같은 플레이북 실행
- [ ] 원격 백업 서버(rest-server)도 역할로 만들어 저장소 계정까지 자동 생성
- [ ] 모니터링 서버(Prometheus·Grafana) 자체도 역할로 구성
- [ ] (선택 영역) 메일·네트워크·AD 를 같은 방식으로
