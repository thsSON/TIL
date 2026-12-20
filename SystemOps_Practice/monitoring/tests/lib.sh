# shellcheck shell=bash
# tests 공용 함수 (source 해서 사용)
# 장애를 일으킨 뒤 Prometheus 에서 알림이 firing 되고, alert-sink 가 firing / resolved 알림을 받는지 기다린다.

PROM="${PROM:-http://localhost:9090}"
MON_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SINK_LOG="$MON_DIR/alert-sink/data/alerts.jsonl"
PASS=0
FAIL=0
declare -a SUMMARY=()

ok()   { echo "  ✅ $*"; PASS=$((PASS + 1)); }
bad()  { echo "  ❌ $*"; FAIL=$((FAIL + 1)); }

# 지금 Prometheus 에서 상태가 STATE(firing|pending)인 알림 이름 목록 (라벨 조건 선택)
#   prom_alerts firing                  → 이름 목록
#   prom_alerts firing 'job=mysql'      → 해당 라벨을 가진 것만
prom_alerts() {
  local state="$1" filter="${2:-}"
  curl -s "$PROM/api/v1/alerts" | python3 -c '
import json, sys
state, flt = sys.argv[1], sys.argv[2]
want = dict(kv.split("=", 1) for kv in flt.split(",") if kv)
for a in json.load(sys.stdin)["data"]["alerts"]:
    if a["state"] == state and all(a["labels"].get(k) == v for k, v in want.items()):
        print(a["labels"]["alertname"])' "$state" "$filter" | sort -u
}

# alert-sink 가 SINCE(epoch) 이후에 받은 알림 중 NAME / STATUS 가 있는가
sink_has() {
  local name="$1" status="$2" since="$3" filter="${4:-}"
  [[ -f "$SINK_LOG" ]] || return 1
  python3 - "$SINK_LOG" "$name" "$status" "$since" "$filter" <<'PY'
import json, sys
from datetime import datetime
log, name, status, since, flt = sys.argv[1:6]
want = dict(kv.split("=", 1) for kv in flt.split(",") if kv)
for line in open(log, encoding="utf-8"):
    r = json.loads(line)
    if r["alertname"] == name and r["status"] == status \
       and datetime.fromisoformat(r["received_at"]).timestamp() >= float(since) \
       and all(r["labels"].get(k) == v for k, v in want.items()):
        sys.exit(0)
sys.exit(1)
PY
}

# 조건이 참이 될 때까지 기다리며 걸린 시간을 WAITED 에 기록. 시간 초과면 1
wait_for() {
  local timeout="$1"; shift
  local start=$SECONDS
  while (( SECONDS - start < timeout )); do
    if "$@"; then WAITED=$(( SECONDS - start )); return 0; fi
    sleep 3
  done
  WAITED=$timeout
  return 1
}

is_firing() { prom_alerts firing "${2:-}" | grep -qx "$1"; }
not_firing() { ! prom_alerts firing "${2:-}" | grep -qx "$1"; }

# 장애 시나리오 하나: 장애 발생 → firing 탐지 → 알림 수신 → 복구 → resolved 수신
#   scenario "제목" 알림이름 '라벨필터' 탐지제한초 해결제한초 장애명령 복구명령
scenario() {
  local title="$1" alert="$2" filter="$3" t_fire="$4" t_resolve="$5" break_cmd="$6" fix_cmd="$7"
  echo "[$title]"
  local t0
  t0=$(date +%s)
  eval "$break_cmd" >/dev/null 2>&1
  if wait_for "$t_fire" is_firing "$alert" "$filter"; then
    local fire_s=$WAITED
    ok "$alert firing (장애 후 ${fire_s}초)"
  else
    bad "$alert 이 ${t_fire}초 안에 firing 되지 않음 (현재 firing: $(prom_alerts firing | tr '\n' ' '))"
    eval "$fix_cmd" >/dev/null 2>&1
    SUMMARY+=("| $title | $alert | 실패 | - | - |")
    return
  fi
  local recv_s="-"
  if wait_for 60 sink_has "$alert" firing "$t0" "$filter"; then
    recv_s=$(( $(date +%s) - t0 ))
    ok "알림 수신 (alert-sink, 장애 후 ${recv_s}초)"
  else
    bad "alert-sink 가 firing 알림을 받지 못함"
  fi
  local t1
  t1=$(date +%s)
  eval "$fix_cmd" >/dev/null 2>&1
  local resolve_s="-"
  if wait_for "$t_resolve" sink_has "$alert" resolved "$t1" "$filter"; then
    resolve_s=$(( $(date +%s) - t1 ))
    ok "복구 후 resolved 알림 수신 (${resolve_s}초)"
  else
    bad "복구 후 ${t_resolve}초 안에 resolved 알림을 받지 못함"
  fi
  SUMMARY+=("| $title | $alert | ${fire_s}초 | ${recv_s}초 | ${resolve_s}초 |")
}

print_summary() {
  echo
  echo "| 시나리오 | 알림 | 탐지(firing) | 알림 수신 | 복구 후 resolved |"
  echo "|---|---|---|---|---|"
  printf '%s\n' "${SUMMARY[@]}"
  echo
  echo "결과: 통과 $PASS / 실패 $FAIL"
}
