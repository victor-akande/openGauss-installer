#!/usr/bin/env bash
# Apply the runtime tuning recorded from the HCIE openGauss lab VM.
# This is not a general-purpose or production host-tuning profile.
set -Eeuo pipefail
IFS=$'\n\t'
umask 077

fail() {
  printf 'ERROR: %s\n' "$*" >&2
  exit 1
}

[[ ${EUID} -eq 0 ]] || fail 'Run as root.'
# shellcheck disable=SC1091
source /etc/os-release
[[ ${ID,,} == openeuler && ${VERSION_ID:-} == '24.03' ]] || \
  fail "This lab profile is limited to openEuler 24.03; detected ${PRETTY_NAME:-unknown}."
[[ $(uname -m) == x86_64 ]] || fail 'This lab profile is for x86_64 only.'
[[ -t 0 && -t 1 ]] || fail 'Run from an interactive terminal.'

DEVICE=${DATA_DEVICE:-sda}
[[ "$DEVICE" =~ ^[A-Za-z0-9._-]+$ ]] || fail 'DATA_DEVICE must be a device name, not a path.'
[[ -d "/sys/block/${DEVICE}/queue" ]] || fail "Block device ${DEVICE} was not found; set DATA_DEVICE to a valid device name."
SCHEDULER_FILE="/sys/block/${DEVICE}/queue/scheduler"
STATE_FILE=''

active_choice() {
  awk '{for (i=1; i<=NF; i++) if ($i ~ /^\[.*\]$/) {gsub(/[\[\]]/, "", $i); print $i; exit}}' "$1"
}

declare -A DESIRED=(
  [net.ipv4.tcp_keepalive_time]=30
  [net.ipv4.tcp_keepalive_intvl]=30
  [kernel.sem]='250 6400000 1000 25600'
  [net.core.somaxconn]=65535
  [kernel.shmall]=1152921504606846720
  [kernel.shmmax]=18446744073709551615
)

for key in "${!DESIRED[@]}"; do
  sysctl -n "$key" >/dev/null 2>&1 || fail "Required sysctl is unavailable: ${key}"
done

declare -A PREVIOUS=()
for key in "${!DESIRED[@]}"; do
  PREVIOUS[$key]=$(sysctl -n "$key")
done
PREVIOUS_SCHEDULER=''
PREVIOUS_THP=''
[[ ! -r "$SCHEDULER_FILE" ]] || PREVIOUS_SCHEDULER=$(active_choice "$SCHEDULER_FILE")
[[ ! -r /sys/kernel/mm/transparent_hugepage/enabled ]] || \
  PREVIOUS_THP=$(active_choice /sys/kernel/mm/transparent_hugepage/enabled)
readonly STATE_FILE="$(mktemp /var/tmp/opengauss-lab-tuning-before.XXXXXX)"

{
  printf 'HCIE lab tuning snapshot: %s\n' "$(date --iso-8601=seconds)"
  printf 'OS: %s\n' "$PRETTY_NAME"
  for key in "${!DESIRED[@]}"; do
    printf 'sysctl %s=%s\n' "$key" "${PREVIOUS[$key]}"
  done
  [[ -z "$PREVIOUS_SCHEDULER" ]] || printf 'scheduler %s=%s\n' "$DEVICE" "$PREVIOUS_SCHEDULER"
  [[ -z "$PREVIOUS_THP" ]] || printf 'transparent_hugepage=%s\n' "$PREVIOUS_THP"
} > "$STATE_FILE"
chmod 0600 "$STATE_FILE"

cat <<INFO
This applies runtime values observed on one HCIE lab VM. They are not a
production tuning profile and will not persist across reboot.

Target disk: ${DEVICE}
Previous values saved to: ${STATE_FILE}
SELinux and firewalld will remain unchanged.
INFO
read -r -p 'Type APPLY LAB TUNING to continue: ' CONFIRM
[[ "$CONFIRM" == 'APPLY LAB TUNING' ]] || { rm -f "$STATE_FILE"; exit 0; }

restore_previous_values() {
  local key
  for key in "${!PREVIOUS[@]}"; do
    sysctl -w "${key}=${PREVIOUS[$key]}" >/dev/null || \
      printf 'Could not restore sysctl %s; see %s.\n' "$key" "$STATE_FILE" >&2
  done
  if [[ -n "$PREVIOUS_SCHEDULER" && -w "$SCHEDULER_FILE" ]]; then
    printf '%s\n' "$PREVIOUS_SCHEDULER" > "$SCHEDULER_FILE" || \
      printf 'Could not restore scheduler; see %s.\n' "$STATE_FILE" >&2
  fi
  if [[ -n "$PREVIOUS_THP" && -w /sys/kernel/mm/transparent_hugepage/enabled ]]; then
    printf '%s\n' "$PREVIOUS_THP" > /sys/kernel/mm/transparent_hugepage/enabled || \
      printf 'Could not restore transparent huge pages; see %s.\n' "$STATE_FILE" >&2
  fi
}

rollback_on_error() {
  local status=$?
  trap - ERR INT TERM
  printf 'A tuning operation failed; restoring saved runtime values.\n' >&2
  restore_previous_values
  exit "$status"
}

rollback_on_signal() {
  trap - ERR INT TERM
  printf 'Interrupted; restoring saved runtime values.\n' >&2
  restore_previous_values
  exit 130
}

trap rollback_on_error ERR
trap rollback_on_signal INT TERM

for key in "${!DESIRED[@]}"; do
  sysctl -w "${key}=${DESIRED[$key]}"
done

if [[ -w "$SCHEDULER_FILE" ]] && grep -qw mq-deadline "$SCHEDULER_FILE"; then
  printf 'mq-deadline\n' > "$SCHEDULER_FILE"
else
  printf 'Skipping I/O scheduler: mq-deadline is unavailable for %s.\n' "$DEVICE" >&2
fi

if [[ -w /sys/kernel/mm/transparent_hugepage/enabled ]]; then
  printf 'never\n' > /sys/kernel/mm/transparent_hugepage/enabled
fi
trap - ERR INT TERM

cat <<DONE

Runtime lab tuning was applied. It resets at reboot unless you make separate,
reviewed persistent configuration changes. See ${STATE_FILE} for the values
that were in effect before this run.
DONE
