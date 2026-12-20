#!/usr/bin/env bash
# run.sh - ansible-playbook 실행 래퍼
#   ./run.sh site.yml            전체 구성
#   ./run.sh site.yml --check    바뀔 내용만 확인 (dry-run)
#   ./run.sh verify.yml          검증
#
# Ansible 은 보안상 누구나 쓸 수 있는(world-writable) 디렉토리의 ansible.cfg 를 무시한다.
# WSL 에서 /mnt/c 아래는 권한이 777 로 보이므로 ANSIBLE_CONFIG 로 설정 파일을 명시한다.
set -euo pipefail
cd "$(dirname "$0")"
export ANSIBLE_CONFIG="$PWD/ansible.cfg"
exec ansible-playbook "$@"
