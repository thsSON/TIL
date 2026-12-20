# "갓 만든 새 서버" 흉내: Ubuntu 26.04 + systemd + SSH + Python + 관리 계정(ops, 공개키)
# 클라우드에서 VM 을 막 만든 상태와 비슷하게 최소한만 넣고, 나머지는 모두 Ansible 이 구성한다.
FROM ubuntu:26.04

ENV DEBIAN_FRONTEND=noninteractive
RUN apt-get update \
 && apt-get install -y --no-install-recommends systemd systemd-sysv dbus openssh-server python3 sudo iproute2 ca-certificates \
 && rm -rf /var/lib/apt/lists/* \
 # 컨테이너에서 의미 없는 systemd 유닛 정리
 && find /etc/systemd/system /lib/systemd/system -path '*.wants/*' \( -name '*getty*' -o -name 'systemd-remount-fs*' \) -delete \
 && useradd -m -s /bin/bash -G sudo ops \
 && echo 'ops ALL=(ALL) NOPASSWD:ALL' > /etc/sudoers.d/ops && chmod 440 /etc/sudoers.d/ops \
 && install -d -m 700 -o ops -g ops /home/ops/.ssh \
 && systemctl enable ssh.socket \
 # 컨테이너는 커널 모듈을 올릴 수 없으므로 끈다 (켜 두면 systemd 상태가 degraded)
 && systemctl mask systemd-modules-load.service

COPY keys/id_ed25519.pub /home/ops/.ssh/authorized_keys
RUN chown ops:ops /home/ops/.ssh/authorized_keys && chmod 600 /home/ops/.ssh/authorized_keys

STOPSIGNAL SIGRTMIN+3
CMD ["/sbin/init"]
