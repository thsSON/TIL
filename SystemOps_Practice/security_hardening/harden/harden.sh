#!/usr/bin/env bash
#
# harden.sh - Linux(Ubuntu) 서버 보안 하드닝 (kisa_audit.sh 취약 항목 조치)
#
# 사용법:
#   sudo ./harden.sh --dry-run            바꿀 내용만 보여 주고 아무것도 바꾸지 않음
#   sudo ./harden.sh [--skip-patch]       적용 (--skip-patch: 보안 업데이트 설치 생략)
#   sudo ./harden.sh --rollback <백업폴더> 적용 전 상태로 되돌림
#
# 원칙:
#   - 바꾸는 파일은 먼저 /var/backups/hardening/<시각>/ 에 원본·권한·계정 설정을 백업한다
#   - SSH·PAM·sudoers 는 문법 검사를 통과해야만 적용한다 (잘못 바꾸면 접속·인증이 끊긴다)
#   - 여러 번 실행해도 결과가 같다 (설정은 drop-in 파일로 덮어씀)
#
# 환경 변수:
#   SSH_PORT (기본 2222)   SSH_USERS (SSH 허용 계정, 기본: UID 1000 이상 첫 계정)

set -Eeuo pipefail
export LC_ALL=C   # chage -l 등의 출력 형식을 고정
umask 077

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
FILES="$SCRIPT_DIR/files"
SSH_PORT="${SSH_PORT:-2222}"
SSH_USERS="${SSH_USERS:-$(awk -F: '$3 >= 1000 && $3 < 65534 {print $1; exit}' /etc/passwd)}"
DRY=0
SKIP_PATCH=0
ROLLBACK=""

while (( $# )); do
  case "$1" in
    --dry-run) DRY=1; shift ;;
    --skip-patch) SKIP_PATCH=1; shift ;;
    --rollback) ROLLBACK="${2:?백업 폴더를 지정하세요}"; shift 2 ;;
    -h|--help) sed -n '3,17p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "알 수 없는 옵션: $1" >&2; exit 2 ;;
  esac
done
[[ $EUID -eq 0 ]] || { echo "root 권한이 필요합니다" >&2; exit 2; }

log()  { printf '%s [%s] %s\n' "$(date '+%T')" "$1" "${*:2}"; }
step() { echo; log STEP "$*"; }

# ---------------------------------------------------------------------------
# 롤백
# ---------------------------------------------------------------------------
if [[ -n "$ROLLBACK" ]]; then
  BK="$ROLLBACK"
  [[ -f "$BK/manifest" ]] || { echo "백업 폴더가 아닙니다: $BK" >&2; exit 2; }
  log INFO "롤백 시작: $BK"
  # 1) 새로 만든 파일 삭제
  while IFS= read -r f; do [[ -n "$f" ]] && rm -f -- "$f" && log INFO "삭제: $f"; done < "$BK/created.list"
  # 2) 바꾼 파일 원본 복원
  while IFS= read -r f; do
    [[ -e "$BK/files$f" ]] && cp -a -- "$BK/files$f" "$f" && log INFO "복원: $f"
  done < "$BK/modified.list"
  # 3) 권한 복원 (경로 소유자 그룹 모드)
  while read -r f o g m; do chown "$o:$g" "$f" && chmod "$m" "$f"; done < "$BK/perms.list"
  # 4) 계정 비밀번호 정책 복원 (계정 최소 최대 경고)
  while read -r u mn mx w; do chage -m "$mn" -M "$mx" -W "$w" "$u"; done < "$BK/chage.list"
  # 5) 서비스 상태 (여러 번 적용했다면 최근 백업부터 차례로 롤백)
  pam-auth-update --package --remove faillock faillock_notify 2>/dev/null || true
  grep -q '^ufw_was_active=0' "$BK/manifest" && ufw --force disable >/dev/null
  systemctl daemon-reload
  systemctl restart ssh.socket fail2ban rsyslog 2>/dev/null || true
  log INFO "롤백 완료. SSH 포트: $(ss -ltnH | awk '{print $4}' | grep -oE ':(22|2222)$' | sort -u | tr '\n' ' ')"
  exit 0
fi

# ---------------------------------------------------------------------------
# 변경 도우미 (dry-run 이면 무엇이 바뀔지만 출력)
# ---------------------------------------------------------------------------
TS="$(date '+%Y%m%d_%H%M%S')"
BK="/var/backups/hardening/$TS"
if (( ! DRY )); then
  mkdir -p "$BK/files"; chmod 700 /var/backups/hardening
  : > "$BK/created.list"; : > "$BK/modified.list"; : > "$BK/perms.list"; : > "$BK/chage.list"
  echo "ufw_was_active=$(ufw status | grep -q 'Status: active' && echo 1 || echo 0)" > "$BK/manifest"
  log INFO "백업 폴더: $BK"
fi

backup() {  # 바꾸기 전 원본 보관 (한 번만)
  local f="$1"
  (( DRY )) && return 0
  if [[ -e "$f" ]]; then
    grep -qxF "$f" "$BK/modified.list" && return 0
    mkdir -p "$BK/files$(dirname "$f")"; cp -a -- "$f" "$BK/files$f"; echo "$f" >> "$BK/modified.list"
  else
    grep -qxF "$f" "$BK/created.list" || echo "$f" >> "$BK/created.list"
  fi
}

# put_file 대상경로 모드 < 내용   : 내용이 다를 때만 교체
put_file() {
  local dst="$1" mode="$2" tmp
  tmp="$(mktemp)"; cat > "$tmp"
  if [[ -f "$dst" ]] && cmp -s "$tmp" "$dst"; then rm -f "$tmp"; log SKIP "$dst (변경 없음)"; return 0; fi
  if (( DRY )); then
    log DRY "$dst 작성:"; diff -u "${dst}" "$tmp" 2>/dev/null | sed 's/^/      /' | tail -n +3 || sed 's/^/      + /' "$tmp"
    rm -f "$tmp"; return 0
  fi
  backup "$dst"; mkdir -p "$(dirname "$dst")"
  install -m "$mode" -o root -g root "$tmp" "$dst"; rm -f "$tmp"
  log DONE "$dst"
}

set_perm() {  # set_perm 파일 소유자:그룹 모드
  local f="$1" og="$2" mode="$3" cur
  cur="$(stat -c '%U:%G %a' "$f")"
  if [[ "$cur" == "$og $mode" ]]; then log SKIP "$f 권한 ($cur)"; return 0; fi
  if (( DRY )); then log DRY "$f 권한 $cur → $og $mode"; return 0; fi
  echo "$f $(stat -c '%U %G %a' "$f")" >> "$BK/perms.list"
  chown "$og" "$f"; chmod "$mode" "$f"
  log DONE "$f 권한 $cur → $og $mode"
}

run() {  # 명령 실행 (dry-run 이면 출력만)
  if (( DRY )); then log DRY "$*"; else "$@"; fi
}

# login.defs 같은 "키 값" 형식 파일의 값 설정
set_kv() {  # set_kv 파일 키 값
  local f="$1" k="$2" v="$3" cur
  cur="$(awk -v k="$k" '$1 == k {print $2}' "$f" | tail -n 1)"
  [[ "$cur" == "$v" ]] && { log SKIP "$f $k=$v"; return 0; }
  if (( DRY )); then log DRY "$f $k: ${cur:-없음} → $v"; return 0; fi
  backup "$f"
  if grep -qE "^[[:space:]]*${k}[[:space:]]" "$f"; then sed -i -E "s|^[[:space:]]*${k}[[:space:]].*|${k}\t${v}|" "$f"
  else printf '%s\t%s\n' "$k" "$v" >> "$f"; fi
  log DONE "$f $k: ${cur:-없음} → $v"
}

# ---------------------------------------------------------------------------
# 1. SSH (U-01, U-68, EX-01~03)
# ---------------------------------------------------------------------------
step "SSH 하드닝: 포트 $SSH_PORT, root 차단, 키 인증만, 허용 계정 그룹 sshusers ($SSH_USERS)"
if ! getent group sshusers >/dev/null; then run groupadd --system sshusers; fi
for u in $SSH_USERS; do
  if ! id -nG "$u" | grep -qw sshusers; then run usermod -aG sshusers "$u"; fi
done
put_file /etc/issue.net 644 < "$FILES/issue.net"
sed "s/@SSH_PORT@/$SSH_PORT/" "$FILES/sshd_hardening.conf" | put_file /etc/ssh/sshd_config.d/00-hardening.conf 644
if (( ! DRY )); then
  if ! sshd -t; then
    log ERROR "sshd 설정 검사 실패 → SSH 설정 원복"; rm -f /etc/ssh/sshd_config.d/00-hardening.conf; exit 1
  fi
  # Ubuntu 22.10+ 는 ssh.socket 으로 대기하며, 포트는 sshd_config 를 읽는 generator 가 정한다
  systemctl daemon-reload
  systemctl restart ssh.socket
  systemctl try-restart ssh.service || true
  sleep 1
  ss -ltnH | awk '{print $4}' | grep -q ":$SSH_PORT\$" && log DONE "SSH 대기 포트 $SSH_PORT 확인" \
    || { log ERROR "SSH 가 $SSH_PORT 에서 대기하지 않음"; exit 1; }
fi

# ---------------------------------------------------------------------------
# 2. 계정·패스워드 정책 (U-02, U-03, U-45~48, U-54, U-56)
# ---------------------------------------------------------------------------
step "패스워드 복잡성 (pwquality) / 계정 잠금 (faillock)"
put_file /etc/security/pwquality.conf.d/90-hardening.conf 644 < "$FILES/pwquality.conf"
put_file /etc/security/faillock.conf 644 < "$FILES/faillock.conf"
put_file /usr/share/pam-configs/faillock 644 < "$FILES/pam-configs/faillock"
put_file /usr/share/pam-configs/faillock_notify 644 < "$FILES/pam-configs/faillock_notify"
if grep -q pam_faillock /etc/pam.d/common-auth; then log SKIP "pam_faillock 이미 적용"
elif (( DRY )); then log DRY "pam-auth-update --enable faillock faillock_notify"
else
  backup /etc/pam.d/common-auth
  pam-auth-update --package --enable faillock faillock_notify
  log DONE "common-auth: $(grep -cE 'pam_faillock' /etc/pam.d/common-auth)줄의 pam_faillock 적용"
fi

step "su 명령 제한 (sudo 그룹만)"
if grep -qE '^[[:space:]]*auth[[:space:]]+required[[:space:]]+pam_wheel\.so' /etc/pam.d/su; then log SKIP "pam_wheel 이미 적용"
elif (( DRY )); then log DRY "/etc/pam.d/su 에 auth required pam_wheel.so use_uid group=sudo"
else
  backup /etc/pam.d/su
  sed -i -E 's|^#[[:space:]]*auth[[:space:]]+required[[:space:]]+pam_wheel\.so$|auth       required   pam_wheel.so use_uid group=sudo|' /etc/pam.d/su
  grep -qE '^auth[[:space:]]+required[[:space:]]+pam_wheel' /etc/pam.d/su && log DONE "/etc/pam.d/su pam_wheel" \
    || { log ERROR "pam_wheel 줄을 찾지 못함"; exit 1; }
fi

step "패스워드 사용 기간 / UMASK / 세션 타임아웃"
set_kv /etc/login.defs PASS_MAX_DAYS 90
set_kv /etc/login.defs PASS_MIN_DAYS 1
set_kv /etc/login.defs PASS_WARN_AGE 7
set_kv /etc/login.defs UMASK 022
# 기존 일반 계정에도 적용 (login.defs 는 새로 만드는 계정에만 적용됨)
while IFS=: read -r u _ uid _; do
  (( uid >= 1000 && uid < 65534 )) || continue
  cur="$(chage -l "$u" | awk -F': ' '/Minimum number/ {mn=$2} /Maximum number/ {mx=$2} /warning/ {w=$2} END {print mn, mx, w}')"
  if [[ "$cur" == "1 90 7" ]]; then log SKIP "$u 비밀번호 기간 (1/90/7)"; continue; fi
  if (( DRY )); then log DRY "chage $u: 최소/최대/경고 $cur → 1 90 7"; continue; fi
  echo "$u $cur" >> "$BK/chage.list"
  chage -m 1 -M 90 -W 7 "$u"; log DONE "chage $u: $cur → 1 90 7"
done < /etc/passwd
put_file /etc/profile.d/99-hardening.sh 644 < "$FILES/profile-hardening.sh"

# ---------------------------------------------------------------------------
# 3. 파일 권한 (U-08, U-11, U-22)  ※ U-09(/etc/hosts)는 예외 처리 (audit/exceptions.conf)
# ---------------------------------------------------------------------------
step "중요 파일 권한"
set_perm /etc/shadow root:shadow 400
set_perm /etc/gshadow root:shadow 400
set_perm /etc/rsyslog.conf root:root 640
set_perm /etc/crontab root:root 640

# ---------------------------------------------------------------------------
# 4. 방화벽 (U-18)
# ---------------------------------------------------------------------------
step "호스트 방화벽 (ufw): 기본 차단, SSH($SSH_PORT)만 허용"
# loopback 은 ufw 가 기본 허용 → 같은 서버의 Prometheus 수집, Docker 포트 프록시(127.0.0.1)는 영향 없음
run ufw default deny incoming
run ufw default allow outgoing
run ufw limit "$SSH_PORT/tcp" comment 'SSH (30초에 6회 초과 연결 시도 차단)'
if ufw status | grep -q 'Status: active'; then log SKIP "ufw 이미 활성"; else run ufw --force enable; fi
run ufw logging low

# ---------------------------------------------------------------------------
# 5. 무차별 대입 차단 (EX-04)
# ---------------------------------------------------------------------------
step "fail2ban: SSH 3회 실패 시 1시간 차단"
sed "s/@SSH_PORT@/$SSH_PORT/" "$FILES/fail2ban-sshd.local" | put_file /etc/fail2ban/jail.d/90-hardening.local 644
if (( ! DRY )); then
  fail2ban-client -t >/dev/null || { log ERROR "fail2ban 설정 검사 실패"; exit 1; }
  systemctl restart fail2ban; sleep 2
  fail2ban-client status sshd | grep -q 'Currently banned' && log DONE "fail2ban sshd jail 동작"
fi

# ---------------------------------------------------------------------------
# 6. 감사·무결성 (EX-06, EX-07)
# ---------------------------------------------------------------------------
step "sudo 사용 기록 → /var/log/sudo.log"
# sudo-rs(Ubuntu 25.10+)는 sudoers 의 logfile 설정을 지원하지 않아 rsyslog 에서 분리한다
put_file /etc/rsyslog.d/30-sudo.conf 644 < "$FILES/rsyslog-sudo.conf"
put_file /etc/logrotate.d/sudo-log 644 < "$FILES/logrotate-sudo"
if (( ! DRY )); then
  rsyslogd -N1 >/dev/null 2>&1 || { log ERROR "rsyslog 설정 검사 실패 → 원복"; rm -f /etc/rsyslog.d/30-sudo.conf; exit 1; }
  systemctl restart rsyslog
fi

step "파일 무결성 점검 (AIDE) 기준 DB"
put_file /etc/aide/aide-hardening.conf 644 < "$FILES/aide-hardening.conf"
put_file /usr/local/sbin/aide_check.sh 755 < "$FILES/aide_check.sh"
put_file /etc/cron.d/aide-check 644 < "$FILES/aide-check.cron"
# 배포판 기본 점검(dailyaidecheck)은 전체 파일시스템 대상이라 이 설정과 겹치므로 끈다
if systemctl is-enabled --quiet dailyaidecheck.timer 2>/dev/null; then run systemctl disable --now dailyaidecheck.timer; fi

# WSL 은 재시작할 때마다 /etc/hosts 를 다시 만들어 AIDE 가 매번 "변경"으로 잡는다 → WSL 에서만 자동 생성 끔
if grep -qi microsoft /proc/sys/kernel/osrelease && ! grep -qE '^[[:space:]]*generateHosts[[:space:]]*=[[:space:]]*false' /etc/wsl.conf 2>/dev/null; then
  if (( DRY )); then log DRY "/etc/wsl.conf [network] generateHosts = false (WSL 전용)"
  else backup /etc/wsl.conf; printf '\n[network]\ngenerateHosts = false\n' >> /etc/wsl.conf; log DONE "/etc/wsl.conf generateHosts=false"; fi
fi

step "auditd 규칙 (실제 서버용. WSL 에서는 커널 감사 기능을 쓸 수 없어 설치만)"
put_file /etc/audit/rules.d/90-hardening.rules 640 < "$FILES/audit-hardening.rules"

# ---------------------------------------------------------------------------
# 7. 보안 패치 (U-42)
# ---------------------------------------------------------------------------
if (( SKIP_PATCH )); then step "보안 패치: 생략 (--skip-patch)"
else
  step "보안 패치 적용 (apt-get upgrade)"
  run apt-get update -qq
  if (( DRY )); then log DRY "apt-get upgrade -y ($(apt-get -s upgrade | grep -c '^Inst ')개 패키지)"
  else DEBIAN_FRONTEND=noninteractive apt-get -y -qq -o Dpkg::Options::=--force-confold upgrade >/dev/null && log DONE "패키지 업데이트"; fi
fi

# AIDE 기준 DB 는 모든 변경(설정·패치)이 끝난 뒤에 만든다. 그래야 이후 변경만 탐지된다.
if (( ! DRY )); then
  aide --config=/etc/aide/aide-hardening.conf --init >/dev/null 2>&1 || true
  mv -f /var/lib/aide/aide.db.new /var/lib/aide/aide.db
  log DONE "AIDE 기준 DB 생성 ($(du -h /var/lib/aide/aide.db | cut -f1))"
  /usr/local/sbin/aide_check.sh >/dev/null 2>&1 || true
fi

echo
if (( DRY )); then log INFO "dry-run 완료: 아무것도 바꾸지 않았습니다"
else
  log INFO "하드닝 완료. 되돌리기: sudo $0 --rollback $BK"
  log INFO "SSH 접속: ssh -p $SSH_PORT <계정>@<서버>  (공개키 인증만 가능, 허용 그룹: sshusers)"
fi
