#!/usr/bin/env bash
#
# security_exporter.sh - 보안 상태를 Prometheus 지표로 기록 (root cron, 1분마다)
#
#   출력: /var/lib/prometheus/node-exporter/security.prom (node_exporter textfile collector)
#
# 지표: 방화벽 활성, fail2ban 동작·차단 IP 수·누적 차단 수, 최근 5분 SSH 인증 실패 수, SSH 대기 포트
# (보안 점검 결과는 audit/report.py 가, AIDE 결과는 aide_check.sh 가 각자 .prom 파일을 쓴다)

set -uo pipefail
export LC_ALL=C
OUT="${1:-/var/lib/prometheus/node-exporter/security.prom}"
SSH_PORT="${SSH_PORT:-2222}"

TMP="$(mktemp "$(dirname "$OUT")/.security.prom.XXXXXX")"
trap 'rm -f -- "$TMP"' EXIT

ufw_active=0
ufw status 2>/dev/null | grep -q 'Status: active' && ufw_active=1

f2b_up=0; banned=0; banned_total=0; failed_now=0
if fail2ban-client ping >/dev/null 2>&1; then
  f2b_up=1
  st="$(fail2ban-client status sshd 2>/dev/null)"
  banned="$(sed -n 's/.*Currently banned:[[:space:]]*\([0-9]*\).*/\1/p' <<< "$st")"
  banned_total="$(sed -n 's/.*Total banned:[[:space:]]*\([0-9]*\).*/\1/p' <<< "$st")"
  failed_now="$(sed -n 's/.*Currently failed:[[:space:]]*\([0-9]*\).*/\1/p' <<< "$st")"
fi

# 최근 5분 SSH 인증 실패 (잘못된 계정·키·비밀번호, 인증 없이 끊긴 접속)
ssh_fail="$(journalctl -u ssh.service --since '-5min' --no-pager -q 2>/dev/null \
  | grep -cE 'Invalid user|Failed (password|publickey)|authentication failure|Connection closed by (authenticating|invalid) user|not allowed because')"

ssh_listen=0
ss -ltnH 2>/dev/null | awk '{print $4}' | grep -q ":$SSH_PORT\$" && ssh_listen=1

{
  echo "# HELP host_firewall_active 호스트 방화벽(ufw) 활성 여부"
  echo "# TYPE host_firewall_active gauge"
  echo "host_firewall_active $ufw_active"
  echo "# HELP fail2ban_up fail2ban 동작 여부"
  echo "# TYPE fail2ban_up gauge"
  echo "fail2ban_up $f2b_up"
  echo "# HELP fail2ban_banned_ips 현재 차단 중인 IP 수"
  echo "# TYPE fail2ban_banned_ips gauge"
  echo "fail2ban_banned_ips{jail=\"sshd\"} ${banned:-0}"
  echo "# HELP fail2ban_banned_total fail2ban 시작 이후 누적 차단 수"
  echo "# TYPE fail2ban_banned_total counter"
  echo "fail2ban_banned_total{jail=\"sshd\"} ${banned_total:-0}"
  echo "# HELP fail2ban_failed_current 차단 기준에 집계 중인 실패 수"
  echo "# TYPE fail2ban_failed_current gauge"
  echo "fail2ban_failed_current{jail=\"sshd\"} ${failed_now:-0}"
  echo "# HELP ssh_auth_failures_5m 최근 5분 SSH 인증 실패 로그 수"
  echo "# TYPE ssh_auth_failures_5m gauge"
  echo "ssh_auth_failures_5m ${ssh_fail:-0}"
  echo "# HELP sshd_listening SSH 가 지정 포트에서 대기 중인지"
  echo "# TYPE sshd_listening gauge"
  echo "sshd_listening{port=\"$SSH_PORT\"} $ssh_listen"
} > "$TMP"
chmod 644 "$TMP"
mv -f -- "$TMP" "$OUT"
trap - EXIT
