# 🛡️ Linux 서버 보안 점검 · 하드닝 · 침해 탐지

> SystemOps Practice **Phase 3** · 전체 계획은 [ROADMAP.md](../ROADMAP.md)를 참고하세요.

## 📌 목적

"보안 설정을 했다"가 아니라 다음을 **증명**하는 것이 목표입니다.

1. **점검:** 서버가 보안 기준(KISA)에 맞는지 자동으로 확인하고 리포트를 남긴다
2. **조치:** 취약 항목을 되돌릴 수 있는 방식으로 고친다
3. **검증:** 실제로 공격해서 막히는지 확인한다
4. **감시:** 공격·설정 변경·파일 변조가 생기면 알림이 온다 (Phase 2 모니터링 연동)

## 결과 요약

| | 하드닝 전 | 하드닝 후 |
|---|:---:|:---:|
| 취약 | **20** | **0** |
| 양호 | 23 | 43 |
| 예외(위험 수용) | 1 | 1 |
| 수동 확인 | 4 | 4 |
| 양호율 (양호+예외 / 자동 판정 항목) | 54.5% | **100%** |

공격 시나리오 테스트 **23/23 통과** · 보안 알림 규칙 8개 (단위 테스트 포함) · Grafana 보안 패널 추가

| 하드닝 전 | 하드닝 후 |
|---|---|
| ![하드닝 전](evidence/2026-12-20_audit_before.png) | ![하드닝 후](evidence/2026-12-20_audit_after.png) |

## 🏗️ 구성

```
                 ┌───────────── 점검 (주 1회) ─────────────┐
                 │ audit/kisa_audit.sh → report.py        │→ HTML·텍스트 리포트, 이전 대비 변화
                 │   49개 항목 (KISA U-xx + 추가 EX-xx)   │→ security_audit.prom
                 └────────────────────────────────────────┘
 [하드닝] harden/harden.sh (--dry-run / --rollback)
   SSH: 2222 포트, root·비밀번호 로그인 차단, 키 인증만, 허용 그룹 sshusers, 경고 배너
   계정: 복잡성(pwquality), 5회 실패 잠금(faillock), su 제한(pam_wheel), 사용 기간, 세션 타임아웃, umask
   방화벽: ufw 기본 차단 + SSH 만 허용(연결 속도 제한)
   fail2ban: 10분 안에 3회 실패 → 1시간 차단 (반복 시 늘어남)
   기록·무결성: sudo 전용 로그, AIDE 무결성 점검(매일), 보안 패치
                                   │
 [감시] security_exporter.sh(1분) · aide_check.sh(매일) → node_exporter → Prometheus → 알림
```

## 📁 파일

```
security_hardening/
├── audit/
│   ├── kisa_audit.sh       # 취약점 점검 (읽기만 함, 시스템 변경 없음)
│   ├── report.py           # 예외 반영, HTML/텍스트 리포트, 이전 결과 비교, 지표 출력
│   └── exceptions.conf     # 예외(위험 수용) 목록: 사유·승인자·기한
├── harden/
│   ├── harden.sh           # 하드닝 (백업, dry-run, rollback, 문법 검사 후 적용)
│   └── files/              # 배포할 설정 파일 (sshd, pwquality, faillock, fail2ban, AIDE, rsyslog 등)
├── exporters/security_exporter.sh   # 방화벽·fail2ban·SSH 인증 실패 → Prometheus 지표
├── scripts/
│   ├── setup_monitoring.sh          # 보안 지표 수집·주간 점검 cron 등록
│   └── aide_accept_changes.sh       # 승인된 변경을 AIDE 기준 DB 에 반영 (변경 관리)
├── tests/test_security.sh  # 공격 시나리오 테스트 (외부 공격자 = network namespace)
├── evidence/               # 점검 리포트 전후, 하드닝 기록, 테스트 결과, 알림 기록
└── INTERVIEW.md            # 면접 예상 질문
```

## 🧪 실행 방법

```bash
sudo apt install openssh-server fail2ban ufw libpam-pwquality aide pamtester

sudo ./audit/kisa_audit.sh                 # 1) 현재 상태 점검 → /var/log/security_audit/latest/report.html
sudo ./harden/harden.sh --dry-run          # 2) 바뀔 내용 미리 보기
sudo ./harden/harden.sh                    # 3) 적용 (백업 폴더가 출력됨)
sudo ./audit/kisa_audit.sh                 # 4) 다시 점검 → 이전 대비 변화 확인
sudo ./scripts/setup_monitoring.sh         # 5) 보안 지표·주간 점검 cron
sudo ./scripts/aide_accept_changes.sh "사유"  #    승인된 변경 반영 (5번도 /etc 를 바꾸므로)
sudo ./tests/test_security.sh              # 6) 공격 시나리오 테스트 (약 1분)

sudo ./harden/harden.sh --rollback /var/backups/hardening/<시각>   # 되돌리기 (여러 번 적용했다면 최근 것부터)
```

> ⚠️ 하드닝 후 SSH 는 **2222 포트, 공개키 인증, sshusers 그룹**만 허용됩니다. 원격 서버에 적용할 때는 키 로그인이 되는 것을 **다른 세션에서 확인한 뒤** 기존 세션을 닫으세요.

## 💡 설계 시 고민한 점

**1. 점검 기준과 판정**
KISA 「주요정보통신기반시설 기술적 취약점 분석·평가 가이드」 Unix 서버 항목(2021년판 번호)을 Ubuntu 기준으로 옮기고,
기준에 없지만 중요한 SSH·무결성 항목은 CIS Benchmark를 참고해 `EX-` 항목으로 추가했습니다.
판정은 양호/취약 두 가지가 아니라 **수동**(계정 정리처럼 사람이 판단할 것), **예외**(위험 수용), **해당없음**까지 다섯 가지입니다.
가이드는 개정되므로 실제 적용 시 최신판의 번호와 기준을 확인해야 합니다.

**2. 설정 문구가 아니라 실제 적용 값으로 판정**
처음에는 `/etc/login.defs`의 UMASK 줄로 판정했는데, Ubuntu 26.04는 그 줄이 없습니다. 실제 로그인 셸의 umask를 확인하니 **0002(그룹 쓰기 허용)** 였습니다.
Ubuntu 기본값(사용자 전용 그룹 + pam_umask)이 그룹 권한을 사용자 권한과 같게 만들기 때문입니다.
설정 파일을 읽는 점검은 오판할 수 있어서, SSH도 `sshd_config` 파일 대신 `sshd -T`(최종 적용 값)로 판정합니다.

**3. 기준을 그대로 적용하면 장애가 나는 항목: 예외 관리**
U-09는 `/etc/hosts`를 600으로 요구하지만, 그러면 일반 사용자 프로세스가 `localhost` 이름 해석을 못 합니다.
무시하거나 억지로 적용하지 않고, `exceptions.conf`에 **사유·보완 통제(AIDE로 변경 감시)·승인자·기한**을 기록해 "예외"로 판정합니다. 기한이 지나면 자동으로 다시 "취약"이 됩니다.

**4. 하드닝은 되돌릴 수 있게, 접속이 끊기지 않게**
- 바꾸는 파일, 권한, 계정 비밀번호 기간을 모두 백업하고 `--rollback`으로 복원합니다.
- `--dry-run`으로 바뀔 내용을 먼저 봅니다.
- SSH(`sshd -t`), sudo/rsyslog, fail2ban 설정은 **문법 검사를 통과해야만** 적용합니다. 실제로 sudo 설정이 검사에서 걸려 적용되지 않고 원복됐습니다(아래 6번).
- 같은 스크립트를 여러 번 실행해도 결과가 같습니다(이미 적용된 것은 SKIP).

**5. Ubuntu 22.10+ 의 SSH 는 소켓 방식**
`ssh.socket`이 포트를 잡고 있어서 `sshd_config`의 Port만 바꾸고 `ssh` 서비스를 재시작해서는 포트가 바뀌지 않습니다.
설정을 읽어 소켓을 만드는 generator가 있으므로 `systemctl daemon-reload` 후 `ssh.socket`을 재시작하고, 실제로 새 포트에서 대기하는지 확인합니다.

**6. Ubuntu 26.04 의 sudo 는 sudo-rs**
`Defaults logfile=`로 sudo 전용 로그를 만들려 했더니 `visudo` 검사에서 `unknown setting`으로 실패했습니다.
Ubuntu 25.10부터 기본 sudo가 Rust로 새로 만든 **sudo-rs**로 바뀌었기 때문입니다. 대신 sudo-rs가 syslog에 남기는 기록을 rsyslog 규칙으로 골라 `/var/log/sudo.log`에 따로 저장하고, 1년 보관(logrotate)합니다.

**7. auditd 대신 AIDE (WSL 의 한계)**
auditd를 설치하니 `Unable to set initial audit startup state`로 시작하지 못했습니다. 커널 메시지는 `audit: initializing netlink subsys (disabled)`.
WSL 배포판은 최상위가 아닌 PID namespace에서 실행되는데, 리눅스 커널은 최상위 namespace에서만 감사 기능을 켤 수 있게 합니다.
- auditd 규칙(`harden/files/audit-hardening.rules`)은 실제 서버용으로 작성해 두었지만 **이 환경에서는 검증하지 못했습니다.**
- 파일 변조 탐지는 AIDE(파일 무결성 점검)로, 관리자 명령 기록은 sudo 로그로 대신했습니다.

**8. AIDE 오탐 줄이기와 변경 관리**
- 디렉토리의 수정 시각은 안에서 임시 파일이 생겼다 지워지기만 해도 바뀌어 `/etc`가 계속 "변경"으로 잡혔습니다. 디렉토리는 권한·소유자만 보고, 파일의 추가·삭제·내용 변경은 파일 규칙으로 잡도록 나눴습니다.
- WSL은 재시작할 때마다 `/etc/hosts`를 다시 만들어서, WSL에서만 자동 생성을 껐습니다(`/etc/wsl.conf`).
- 패치나 설정 변경 같은 승인된 변경 뒤에는 `aide_accept_changes.sh "사유"`로 **변경 내역을 보고, 사유를 기록한 뒤** 기준 DB를 갱신합니다. 아무 확인 없이 갱신하면 침해로 생긴 변경까지 덮어씁니다.

**9. 방화벽이 Docker·모니터링을 막지 않는지 먼저 확인**
WSL의 Ubuntu와 Docker Desktop은 같은 네트워크 namespace를 씁니다. ufw를 켜기 전에 확인한 결과
Prometheus의 수집 요청과 Docker 포트 프록시가 모두 **127.0.0.1(loopback)** 으로 들어와 ufw의 기본 허용 대상이었습니다. 적용 후에도 테스트로 다시 확인했습니다.

**10. "외부 공격자"를 어떻게 흉내 냈나**
fail2ban은 127.0.0.1을 차단하지 않고(ignoreip), 같은 서버에서 접속하면 방화벽도 통과합니다.
그래서 network namespace로 **별도 네트워크의 공격자(10.200.0.2)** 를 만들고 veth로 서버(10.200.0.1)와 연결했습니다.
거부 정책 테스트(root, 비밀번호, 허용 그룹 밖 계정)는 localhost에서 해서 테스트 도중 차단되지 않게 했습니다.

## ✅ 공격 시나리오 테스트 — 23/23 통과

환경: Ubuntu 26.04.1 LTS (WSL2) · OpenSSH 10.2 · fail2ban 1.1.0 · sudo-rs 0.2.13 · AIDE 0.19.2 · 원본: [`evidence/2026-12-20_test_security.txt`](evidence/2026-12-20_test_security.txt)

| 분류 | 시나리오 | 결과 |
|---|---|---|
| SSH | 기본 포트 22 닫힘 / 외부에서 허용 계정 키 로그인 성공 / 경고 배너 표시 | ✅ |
| | root 로그인 거부 / 비밀번호 인증 미제공 / 허용 그룹 밖 계정은 키가 맞아도 거부 | ✅ |
| 무차별 대입 | 외부에서 없는 계정으로 4회 시도 → fail2ban 이 **1초 만에** 차단 | ✅ |
| | 차단된 IP 는 올바른 키로도 접속 불가 / 관리자(다른 출발지)는 영향 없음 | ✅ |
| 방화벽 | 외부에서 node_exporter(9100) 차단 / 내부 모니터링·MySQL(Docker) 영향 없음 | ✅ |
| 계정 | 약한 비밀번호(`password1`)·짧은 비밀번호 거부 / 복잡한 비밀번호 허용 | ✅ |
| | 5회 실패 → 잠금 → 올바른 비밀번호도 거부 → 관리자 해제 후 로그인 | ✅ |
| | sudo 그룹이 아닌 계정의 `su` 차단 / 로그인 셸 TMOUT=600, umask 0022 | ✅ |
| 무결성·기록 | `/etc/issue.net` 변조를 AIDE 가 탐지 / sudo 사용이 `/var/log/sudo.log` 에 기록 | ✅ |

### 모니터링 연동 (Phase 2)

테스트 중 실제로 받은 알림 ([`evidence/2026-12-20_security_alerts.txt`](evidence/2026-12-20_security_alerts.txt)):

```
[FIRING  ] SecurityAuditVulnerable: 보안 점검 취약 항목 20건      ← 하드닝 전 점검 결과
[FIRING  ] FileIntegrityChanged: 중요 파일 변경 탐지 (AIDE): 18건  ← 변조 테스트
[FIRING  ] SSHBruteForceBlocked: SSH 무차별 대입 시도 차단 (1건, 최근 10분)
[RESOLVED] SecurityAuditVulnerable: 보안 점검 취약 항목 20건      ← 하드닝 후 재점검
```

| 알림 | 조건 | 심각도 |
|---|---|---|
| FirewallDisabled | 방화벽 꺼짐 1분 | critical |
| Fail2banDown | fail2ban 중단 2분 | critical |
| SSHBruteForceBlocked | 최근 10분 사이 fail2ban 차단 발생 | warning |
| SSHAuthFailuresHigh | SSH 인증 실패 5분 20건 초과 2분 (분산 공격 대비) | warning |
| FileIntegrityChanged | AIDE 가 중요 파일 변경 탐지 | warning |
| FileIntegrityCheckStale | AIDE 점검 26시간 넘게 성공 없음 | warning |
| SecurityAuditVulnerable / Stale | 점검 취약 항목 존재 / 8일 넘게 점검 없음 | warning |

대시보드의 보안 영역: [`monitoring/evidence/2026-12-20_dashboard_security.png`](../monitoring/evidence/2026-12-20_dashboard_security.png)

## 🔜 다음 단계

- [ ] (Phase 4) Ansible role 로 하드닝 재구현 → 새 서버에 한 번에 적용
- [ ] 실제 VM 에서 auditd 규칙 검증 (`ausearch -k identity`)
- [ ] (선택) Wazuh: 여러 서버의 로그를 모아 탐지 (SIEM)
- [ ] SUID 파일 목록을 기준선으로 저장하고 새로 생기면 알림
