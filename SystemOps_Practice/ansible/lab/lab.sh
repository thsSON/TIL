#!/usr/bin/env bash
# lab.sh - 실습용 새 서버 관리
#   up    : 키가 없으면 만들고, 이미지 빌드 후 실행 (SSH 준비될 때까지 대기)
#   down  : 삭제
#   reset : 삭제 후 처음 상태로 다시 생성 (재현성 테스트용)
set -euo pipefail
SELF="$(cd "$(dirname "$0")" && pwd)/$(basename "$0")"
cd "$(dirname "$SELF")"
KEY="$HOME/.ssh/ansible_lab_ed25519"
case "${1:-up}" in
  up)
    # 개인 키는 Linux 홈에 둔다. Windows 디스크(/mnt/c)는 권한이 777 로 보여 ssh 가 키 사용을 거부한다
    if [[ ! -f "$KEY" ]]; then
      install -d -m 700 "$HOME/.ssh"
      ssh-keygen -q -t ed25519 -N '' -C ansible-lab -f "$KEY"
    fi
    mkdir -p keys && cp "$KEY.pub" keys/id_ed25519.pub   # 이미지 빌드용 공개키만 복사
    docker compose up -d --build --wait 2>&1 | tail -2
    for i in $(seq 30); do
      if ssh -q -o BatchMode=yes -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null \
           -i "$KEY" -p 2201 ops@127.0.0.1 true 2>/dev/null; then
        echo "srv-new 준비 완료 (SSH 127.0.0.1:2201, ${i}초)"; exit 0
      fi
      sleep 1
    done
    echo "SSH 접속 실패" >&2; exit 1 ;;
  down)  docker compose down -v ;;
  reset) docker compose down -v; "$SELF" up ;;
  *) echo "사용법: $0 up|down|reset" >&2; exit 2 ;;
esac
