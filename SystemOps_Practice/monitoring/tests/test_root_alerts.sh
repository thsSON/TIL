#!/usr/bin/env bash
#
# test_root_alerts.sh - root 권한이 필요한 장애 시나리오 (디스크 사용량 증가, node_exporter 중지)
#
# 사용법:  sudo ./tests/test_root_alerts.sh      (약 6분)
#
# 디스크: 100MB 짜리 가상 디스크(loop device)를 /srv/disktest 에 붙여서 실제로 채운다.
#         운영 디스크(/)는 건드리지 않는다. 끝나면 분리하고 이미지 파일을 지운다.
#         주의: /mnt 아래에 붙이면 안 된다. Ubuntu 패키지 node_exporter 는 기본값으로 /mnt, /media 를
#         수집하지 않는다 (--collector.filesystem.mount-points-exclude). 처음에 /mnt 에 붙였다가 알림이 울리지 않아 발견.

set -uo pipefail
source "$(dirname "$0")/lib.sh"
AM="${AM:-http://localhost:9093}"

[[ $EUID -eq 0 ]] || { echo "root 로 실행하세요: sudo $0"; exit 2; }

IMG=/var/tmp/disktest.img
MNT=/srv/disktest

cleanup() {
  systemctl start prometheus-node-exporter 2>/dev/null
  if mountpoint -q "$MNT"; then umount "$MNT"; fi
  rm -f "$IMG"; rmdir "$MNT" 2>/dev/null
}
# shellcheck disable=SC2154  # rc 는 trap 문자열 안에서 대입된다
trap 'rc=$?; cleanup; exit $rc' EXIT   # 정리 작업이 종료 코드를 덮어쓰지 않게

# 사용률이 TARGET% 이상이 될 때까지 파일을 채운다 (node_exporter 와 같은 계산: 1 - avail/size)
fill_to() {
  local target="$1" bsize blocks bavail need
  read -r bsize blocks bavail < <(stat -f -c '%S %b %a' "$MNT")
  need=$(( bavail * bsize - blocks * bsize * (100 - target) / 100 + 2 * 1024 * 1024 ))
  (( need > 0 )) && fallocate -l "$need" "$MNT/fill_$target"
  df -h "$MNT" | tail -n 1 | awk '{print "     사용률 " $5}'
}

echo "[준비] 100MB 가상 디스크를 $MNT 에 연결"
truncate -s 100M "$IMG" && mkfs.ext4 -q -F "$IMG" && mkdir -p "$MNT" && mount -o loop "$IMG" "$MNT" \
  || { echo "가상 디스크 준비 실패"; exit 1; }
df -h "$MNT" | tail -n 1 | awk '{print "     " $2 " 중 " $5 " 사용"}'

# ── 1. 디스크 80% 초과 → warning ─────────────────────────────────────
scenario_disk() {
  echo "[디스크 사용량 증가 85% → 95%]"
  local t0; t0=$(date +%s)
  fill_to 85
  if wait_for 150 is_firing DiskSpaceLow "mountpoint=$MNT"; then ok "DiskSpaceLow firing (85%, ${WAITED}초)"; else bad "DiskSpaceLow 미발생"; fi
  if wait_for 60 sink_has DiskSpaceLow firing "$t0" "mountpoint=$MNT"; then ok "DiskSpaceLow 알림 수신"; else bad "DiskSpaceLow 알림 미수신"; fi
  local low_s=$(( $(date +%s) - t0 ))

  local t1; t1=$(date +%s)
  fill_to 95
  if wait_for 150 is_firing DiskSpaceCritical "mountpoint=$MNT"; then ok "DiskSpaceCritical firing (95%, ${WAITED}초)"; else bad "DiskSpaceCritical 미발생"; fi
  if wait_for 60 sink_has DiskSpaceCritical firing "$t1" "mountpoint=$MNT"; then ok "DiskSpaceCritical 알림 수신"; else bad "DiskSpaceCritical 알림 미수신"; fi
  local crit_s=$(( $(date +%s) - t1 ))

  # 억제 규칙: 같은 대상·마운트에 critical 이 있으면 warning 은 Alertmanager 에서 suppressed
  if wait_for 60 bash -c "[[ \$(curl -s '$AM/api/v2/alerts?filter=alertname=\"DiskSpaceLow\"' | python3 -c 'import json,sys; a=[x for x in json.load(sys.stdin) if x[\"labels\"].get(\"mountpoint\")==\"$MNT\"]; print(a[0][\"status\"][\"state\"] if a else \"none\")') == suppressed ]]"; then
    ok "억제 규칙 동작: critical 이 울리자 DiskSpaceLow(warning)는 suppressed"
  else
    bad "DiskSpaceLow 가 suppressed 되지 않음"
  fi

  local t2; t2=$(date +%s)
  rm -f "$MNT"/fill_*
  if wait_for 180 sink_has DiskSpaceCritical resolved "$t2" "mountpoint=$MNT"; then ok "공간 정리 후 resolved 수신 ($(( $(date +%s) - t2 ))초)"; else bad "resolved 미수신"; fi
  SUMMARY+=("| 디스크 85% | DiskSpaceLow | - | ${low_s}초 | - |")
  SUMMARY+=("| 디스크 95% | DiskSpaceCritical (+ warning 억제) | - | ${crit_s}초 | $(( $(date +%s) - t2 ))초 |")
}
scenario_disk

# ── 2. 서버 모니터링 에이전트(node_exporter) 중지 ──────────────────────
scenario "node_exporter 중지" TargetDown "job=node" 150 120 \
  "systemctl stop prometheus-node-exporter" \
  "systemctl start prometheus-node-exporter"

print_summary
(( FAIL == 0 ))
