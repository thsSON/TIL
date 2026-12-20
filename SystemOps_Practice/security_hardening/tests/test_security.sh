#!/usr/bin/env bash
#
# test_security.sh - 하드닝이 실제로 공격을 막는지 검증 (root 로 실행, 약 3분)
#
#   sudo ./tests/test_security.sh
#
# 외부 공격자 흉내: network namespace "attacker"(10.200.0.2) ↔ 서버(10.200.0.1) 를 veth 로 연결해서
# 다른 컴퓨터에서 들어오는 접속처럼 테스트한다. 끝나면 모두 정리한다.
#   - 테스트 계정 sectest (sudo·sshusers 그룹 아님), 테스트용 SSH 키 (dev 의 authorized_keys 에 잠시 추가)
#   - AIDE 테스트로 /etc/issue.net 을 잠시 바꾸므로, 끝나면 AIDE 기준 DB 를 다시 만든다

set -uo pipefail
export LC_ALL=C.UTF-8
[[ $EUID -eq 0 ]] || { echo "root 로 실행하세요: sudo $0"; exit 2; }

SSH_PORT="${SSH_PORT:-2222}"
ADMIN_USER="${ADMIN_USER:-$(awk -F: '$3 >= 1000 && $3 < 65534 {print $1; exit}' /etc/passwd)}"
ADMIN_HOME="$(getent passwd "$ADMIN_USER" | cut -d: -f6)"
WORK="$(mktemp -d)"
NS=attacker
HOST_IP=10.200.0.1
ATT_IP=10.200.0.2
STRONG_PW='Lab#Sec2026!x'
PASS=0; FAIL=0
declare -a SUMMARY=()

ok()  { echo "  ✅ $*"; PASS=$((PASS + 1)); }
bad() { echo "  ❌ $*"; FAIL=$((FAIL + 1)); }
check() { local d="$1"; shift; if "$@"; then ok "$d"; else bad "$d"; fi; }
in_ns() { ip netns exec "$NS" "$@"; }
SSH_OPTS=(-o BatchMode=yes -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o ConnectTimeout=5 -o LogLevel=ERROR)

cleanup() {
  rc=$?
  fail2ban-client set sshd unbanip "$ATT_IP" >/dev/null 2>&1
  ip netns del "$NS" 2>/dev/null; ip link del veth-host 2>/dev/null
  sed -i '/security-test-key$/d' "$ADMIN_HOME/.ssh/authorized_keys" 2>/dev/null
  userdel -r sectest >/dev/null 2>&1
  if [[ -f "$WORK/issue.net.orig" ]]; then cp -a "$WORK/issue.net.orig" /etc/issue.net; fi
  # 테스트로 바뀐 파일 상태를 기준으로 AIDE 기준 DB 를 다시 만든다
  aide --config=/etc/aide/aide-hardening.conf --init >/dev/null 2>&1 && mv -f /var/lib/aide/aide.db.new /var/lib/aide/aide.db
  # 지표도 다시 써야 FileIntegrityChanged 알림이 다음 정기 점검(매일 03:40)까지 남지 않는다
  /usr/local/sbin/aide_check.sh >/dev/null 2>&1
  rm -rf "$WORK"
  exit $rc
}
trap cleanup EXIT

echo "[준비] 공격자 네트워크($ATT_IP), 테스트 계정, 테스트 SSH 키"
ip netns add "$NS"
ip link add veth-host type veth peer name veth-att
ip link set veth-att netns "$NS"
ip addr add "$HOST_IP/24" dev veth-host && ip link set veth-host up
in_ns ip addr add "$ATT_IP/24" dev veth-att; in_ns ip link set veth-att up; in_ns ip link set lo up
ssh-keygen -q -t ed25519 -N '' -C security-test-key -f "$WORK/key"
install -d -m 700 -o "$ADMIN_USER" -g "$ADMIN_USER" "$ADMIN_HOME/.ssh"
cat "$WORK/key.pub" >> "$ADMIN_HOME/.ssh/authorized_keys"
chown "$ADMIN_USER:$ADMIN_USER" "$ADMIN_HOME/.ssh/authorized_keys"; chmod 600 "$ADMIN_HOME/.ssh/authorized_keys"
useradd -m -s /bin/bash sectest
echo "sectest:$STRONG_PW" | chpasswd
install -d -m 700 -o sectest -g sectest /home/sectest/.ssh
install -m 600 -o sectest -g sectest "$WORK/key.pub" /home/sectest/.ssh/authorized_keys
cp -a /etc/issue.net "$WORK/issue.net.orig"

# ── 1. SSH 정책 ─────────────────────────────────────────────────────────
# 거부 테스트는 localhost 에서 (fail2ban ignoreip 대상 → 테스트 도중 차단되지 않음)
echo "[1] SSH 접속 정책"
ssh_try() { local where="$1" user="$2"; shift 2; ssh "${SSH_OPTS[@]}" -p "$SSH_PORT" "$@" "$user@$where" 'echo LOGIN_OK' 2>&1; }
out="$(in_ns bash -c "timeout 4 bash -c '</dev/tcp/$HOST_IP/22'" 2>&1)" && bad "22번 포트가 열려 있음" || ok "기본 포트 22 닫힘 (SSH 는 $SSH_PORT)"
out="$(in_ns ssh "${SSH_OPTS[@]}" -i "$WORK/key" -p "$SSH_PORT" "$ADMIN_USER@$HOST_IP" 'echo LOGIN_OK' 2>&1)"
check "외부에서 허용 계정($ADMIN_USER) 키 로그인 성공" grep -q LOGIN_OK <<< "$out"
out="$(ssh -v "${SSH_OPTS[@]}" -i "$WORK/key" -p "$SSH_PORT" "$ADMIN_USER@127.0.0.1" true 2>&1)"
check "접속 시 경고 배너 표시" grep -q "Authorized users only" <<< "$out"
out="$(ssh_try 127.0.0.1 root -i "$WORK/key")"
check "root 원격 로그인 거부" bash -c '! grep -q LOGIN_OK <<< "$1" && grep -q "Permission denied" <<< "$1"' _ "$out"
out="$(ssh_try 127.0.0.1 "$ADMIN_USER" -o PubkeyAuthentication=no -o PreferredAuthentications=password,keyboard-interactive)"
check "비밀번호 인증 미제공 (Permission denied (publickey))" grep -q "Permission denied (publickey)" <<< "$out"
out="$(ssh_try 127.0.0.1 sectest -i "$WORK/key")"
check "허용 그룹(sshusers) 밖 계정은 키가 맞아도 거부" bash -c '! grep -q LOGIN_OK <<< "$1"' _ "$out"

# ── 2. SSH 무차별 대입 → fail2ban 차단 ───────────────────────────────────
echo "[2] SSH 무차별 대입 (외부 $ATT_IP 에서 존재하지 않는 계정으로 반복 시도)"
fail2ban-client set sshd unbanip "$ATT_IP" >/dev/null 2>&1
t0=$SECONDS
for u in admin oracle test ubuntu; do
  in_ns ssh "${SSH_OPTS[@]}" -o PubkeyAuthentication=no -p "$SSH_PORT" "$u@$HOST_IP" true >/dev/null 2>&1
done
banned=0
for _ in $(seq 20); do
  if fail2ban-client status sshd | grep -q "$ATT_IP"; then banned=1; break; fi
  sleep 1
done
ban_s=$(( SECONDS - t0 ))
check "fail2ban 이 $ATT_IP 차단 (시도 시작 후 ${ban_s}초)" test "$banned" = 1
out="$(in_ns ssh "${SSH_OPTS[@]}" -i "$WORK/key" -p "$SSH_PORT" "$ADMIN_USER@$HOST_IP" 'echo LOGIN_OK' 2>&1)"
check "차단된 IP 는 올바른 키로도 접속 불가" bash -c '! grep -q LOGIN_OK <<< "$1"' _ "$out"
out="$(ssh "${SSH_OPTS[@]}" -i "$WORK/key" -p "$SSH_PORT" "$ADMIN_USER@127.0.0.1" 'echo LOGIN_OK' 2>&1)"
check "다른 출발지(관리자)의 접속은 영향 없음" grep -q LOGIN_OK <<< "$out"
grep -h "Ban $ATT_IP" /var/log/fail2ban.log | tail -n 1 | sed 's/^/     로그: /'
fail2ban-client set sshd unbanip "$ATT_IP" >/dev/null
SUMMARY+=("| SSH 무차별 대입 | 4회 시도 후 차단 | ${ban_s}초 |")

# ── 3. 방화벽 ───────────────────────────────────────────────────────────
echo "[3] 호스트 방화벽 (ufw)"
in_ns timeout 4 bash -c "</dev/tcp/$HOST_IP/9100" 2>/dev/null && bad "외부에서 node_exporter(9100) 접속됨" || ok "외부에서 node_exporter(9100) 차단"
check "서버 내부(127.0.0.1)에서는 9100 접속 가능 (모니터링 영향 없음)" bash -c "timeout 3 bash -c '</dev/tcp/127.0.0.1/9100'"
down="$(curl -s localhost:9090/api/v1/targets 2>/dev/null | python3 -c 'import json,sys; print(" ".join(t["labels"]["job"] for t in json.load(sys.stdin)["data"]["activeTargets"] if t["health"]!="up"))' 2>/dev/null)"
check "Prometheus 수집 대상 모두 up (방화벽 적용 후에도)" test -z "$down"
check "MySQL(127.0.0.1:3307) 접속 가능 (Docker 포트 영향 없음)" bash -c "timeout 3 bash -c '</dev/tcp/127.0.0.1/3307'"

# ── 4. 계정·PAM 정책 ────────────────────────────────────────────────────
echo "[4] 계정·패스워드 정책"
check "약한 비밀번호 거부 (password1)" bash -c '! echo "sectest:password1" | chpasswd 2>/dev/null'
check "짧은 비밀번호 거부 (Ab1!)" bash -c '! echo "sectest:Ab1!" | chpasswd 2>/dev/null'
check "복잡성을 만족하는 비밀번호는 허용" bash -c "echo 'sectest:$STRONG_PW' | chpasswd"
faillock --user sectest --reset
for _ in 1 2 3 4 5; do echo "wrong-password" | pamtester login sectest authenticate >/dev/null 2>&1; done
fails="$(faillock --user sectest | grep -c ' V$')"
check "잘못된 비밀번호 5회 → 실패 기록 ${fails}건" test "$fails" -ge 5
check "잠긴 뒤에는 올바른 비밀번호도 거부 (계정 잠금)" bash -c "! echo '$STRONG_PW' | pamtester login sectest authenticate >/dev/null 2>&1"
faillock --user sectest --reset
check "관리자가 잠금 해제(faillock --reset) 후 로그인 가능" bash -c "echo '$STRONG_PW' | pamtester login sectest authenticate >/dev/null 2>&1"
out="$(runuser -u sectest -- su -c true root </dev/null 2>&1)"
check "sudo 그룹이 아닌 계정의 su 차단 (pam_wheel): '$out'" grep -qi "permission denied" <<< "$out"
out="$(su -l sectest -c 'echo "TMOUT=$TMOUT umask=$(umask)"' 2>&1 | tail -n 1)"
check "로그인 셸 세션 타임아웃·umask ($out)" grep -q "TMOUT=600 umask=0022" <<< "$out"

# ── 5. 무결성·감사 기록 ─────────────────────────────────────────────────
echo "[5] 파일 무결성 점검 (AIDE)·관리자 명령 기록"
/usr/local/sbin/aide_check.sh >/dev/null 2>&1
before="$(sed -n 's/aide_changed_entries{change="changed"} //p' /var/lib/prometheus/node-exporter/security_aide.prom)"
echo "# tampered by test" >> /etc/issue.net
t0=$SECONDS
/usr/local/sbin/aide_check.sh >/dev/null 2>&1
log="$(ls -t /var/log/aide/aide-check-*.log | head -n 1)"
after="$(sed -n 's/aide_changed_entries{change="changed"} //p' /var/lib/prometheus/node-exporter/security_aide.prom)"
# (변경 항목 수에는 테스트 준비로 바뀐 계정 파일·키 파일도 포함됨)
check "AIDE 가 /etc/issue.net 변조 탐지 (변경 항목 $before → $after, $(( SECONDS - t0 ))초)" grep -q "/etc/issue.net" "$log"
runuser -u "$ADMIN_USER" -- true
sudo -u "$ADMIN_USER" true
check "sudo 사용이 /var/log/sudo.log 에 기록" bash -c "tail -n 3 /var/log/sudo.log | grep -q 'USER=$ADMIN_USER'"

echo
echo "| 시나리오 | 내용 | 소요 |"
echo "|---|---|---|"
printf '%s\n' "${SUMMARY[@]}"
echo
echo "결과: 통과 $PASS / 실패 $FAIL"
(( FAIL == 0 ))
