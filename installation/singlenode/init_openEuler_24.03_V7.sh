#!/usr/bin/env bash
# Apply the host runtime settings used for the HCIE openGauss V7 lab VM.
# This intentionally leaves SELinux, firewalld, hostname, SSH and swap unchanged.
set -Eeuo pipefail

if [[ ${EUID} -ne 0 ]]; then
  echo "Run as root: sudo bash $0" >&2
  exit 1
fi

if ! grep -q 'openEuler' /etc/os-release || ! grep -q '24\.03' /etc/os-release; then
  echo "This helper is intended for openEuler 24.03." >&2
  exit 1
fi

if [[ ! -d /sys/block/sda/queue ]]; then
  echo "Expected /sys/block/sda/queue; inspect your device name before applying scheduler settings." >&2
  exit 1
fi

# openGauss V7 pre-install recommendations observed on openEuler 24.03.
# These runtime changes reset after reboot; persist them only after reviewing your host policy.
sysctl -w net.ipv4.tcp_keepalive_time=30
sysctl -w net.ipv4.tcp_keepalive_intvl=30
sysctl -w kernel.sem='250 6400000 1000 25600'
sysctl -w net.core.somaxconn=65535
sysctl -w kernel.shmall=1152921504606846720
sysctl -w kernel.shmmax=18446744073709551615

if [[ -w /sys/block/sda/queue/scheduler ]] && grep -qw mq-deadline /sys/block/sda/queue/scheduler; then
  echo mq-deadline > /sys/block/sda/queue/scheduler
else
  echo "mq-deadline is unavailable for /sys/block/sda/queue/scheduler; leaving the current scheduler." >&2
fi

if [[ -w /sys/kernel/mm/transparent_hugepage/enabled ]]; then
  echo never > /sys/kernel/mm/transparent_hugepage/enabled
fi

cat <<'MSG'
Runtime lab settings applied. They are not persisted across reboot.
Review and persist only the settings appropriate for your own host policy.
SELinux and firewalld were left enabled.
MSG
