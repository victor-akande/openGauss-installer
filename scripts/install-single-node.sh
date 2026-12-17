#!/usr/bin/env bash
# Interactive single-node openGauss 7.0.0 Enterprise installer.
# Supported target: openEuler 24.03 x86_64, including WSL2 for lab/evaluation.
set -Eeuo pipefail
IFS=$'\n\t'
umask 022

readonly OPENGAUSS_VERSION='7.0.0'
readonly OS_VERSION='24.03'
readonly ARCH='x86_64'
readonly PACKAGE_NAME="openGauss-All-${OPENGAUSS_VERSION}-openEuler${OS_VERSION}-${ARCH}.tar.gz"
readonly PACKAGE_URL="https://opengauss.obs.cn-south-1.myhuaweicloud.com/${OPENGAUSS_VERSION}/openEuler${OS_VERSION}/x86/${PACKAGE_NAME}"
readonly PACKAGE_SHA256='12a0242549b628a4feba242616cf945b682f3cacecf11d7d86a92107a31c8470'
readonly INSTALL_ROOT="/opt/hcie-opengauss/${OPENGAUSS_VERSION}"
readonly CLUSTER_ROOT='/opt/huawei/install'
readonly PORT='15400'
readonly LOCK_FILE='/run/lock/opengauss-single-node-install.lock'
readonly STATE_FILE="${INSTALL_ROOT}/.installer-state"
readonly STATE_FORMAT='1'
SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)

declare -a STAGES=(dependencies download extract configure readiness preinstall install verify)
declare -A STAGE_STATUS=()
MODE='new'
RETRY_STAGE=''
NODE_NAME=''
NODE_IP=''
STATE_INITIALIZED=0
CURRENT_STAGE=''
IS_WSL=0
ENVIRONMENT_LABEL='native openEuler'

fail() {
  printf 'ERROR: %s\n' "$*" >&2
  exit 1
}

info() {
  printf '\n==> %s\n' "$*"
}

usage() {
  cat <<'USAGE'
Usage:
  sudo bash scripts/install-single-node.sh
  sudo bash scripts/install-single-node.sh --resume
  sudo bash scripts/install-single-node.sh --resume --retry-stage preinstall
  sudo bash scripts/install-single-node.sh --resume --retry-stage install

Without options, start a new installation. --resume continues from the first
incomplete stage in the saved installation state. Failed or interrupted
gs_preinstall/gs_install stages require the matching --retry-stage option
after inspecting the vendor error and repairing the host.
USAGE
}

while (($#)); do
  case "$1" in
    --resume)
      [[ "$MODE" == new ]] || fail '--resume may only be specified once.'
      MODE='resume'
      shift
      ;;
    --retry-stage)
      [[ -z "$RETRY_STAGE" && $# -ge 2 ]] || fail '--retry-stage requires one stage name.'
      RETRY_STAGE=$2
      shift 2
      ;;
    --help|-h)
      usage
      exit 0
      ;;
    *)
      fail "Unknown option: $1"
      ;;
  esac
done

if [[ -n "$RETRY_STAGE" ]]; then
  [[ "$MODE" == resume ]] || fail '--retry-stage can only be used with --resume.'
  [[ "$RETRY_STAGE" == preinstall || "$RETRY_STAGE" == install ]] || \
    fail 'Retryable vendor stages are: preinstall and install.'
fi

save_state() {
  local tmp stage
  tmp=$(mktemp "${STATE_FILE}.XXXXXX") || return 1
  {
    printf 'format=%s\n' "$STATE_FORMAT"
    printf 'node=%s\n' "$NODE_NAME"
    printf 'ip=%s\n' "$NODE_IP"
    for stage in "${STAGES[@]}"; do
      printf 'stage.%s=%s\n' "$stage" "${STAGE_STATUS[$stage]:-pending}"
    done
  } > "$tmp" || { rm -f -- "$tmp"; return 1; }
  chmod 0600 "$tmp" || { rm -f -- "$tmp"; return 1; }
  mv -f -- "$tmp" "$STATE_FILE"
}

load_state() {
  local key value stage
  local found_format=0 found_node=0 found_ip=0

  [[ -f "$STATE_FILE" && ! -L "$STATE_FILE" && -O "$STATE_FILE" ]] || \
    fail "No safe installer checkpoint found at ${STATE_FILE}; inspect the installation before continuing."

  while IFS='=' read -r key value; do
    case "$key" in
      format)
        [[ "$value" == "$STATE_FORMAT" ]] || fail "Unsupported checkpoint format in ${STATE_FILE}."
        found_format=1
        ;;
      node)
        NODE_NAME=$value
        found_node=1
        ;;
      ip)
        NODE_IP=$value
        found_ip=1
        ;;
      stage.*)
        stage=${key#stage.}
        case "$stage" in
          dependencies|download|extract|configure|readiness|preinstall|install|verify) ;;
          *) fail "Unknown stage in checkpoint: ${stage}" ;;
        esac
        case "$value" in
          pending|running|failed|interrupted|done) STAGE_STATUS[$stage]=$value ;;
          *) fail "Invalid checkpoint status for ${stage}: ${value}" ;;
        esac
        ;;
      '')
        ;;
      *)
        fail "Unrecognized data in installer checkpoint: ${key}"
        ;;
    esac
  done < "$STATE_FILE"

  ((found_format && found_node && found_ip)) || fail "Incomplete installer checkpoint: ${STATE_FILE}"
  for stage in "${STAGES[@]}"; do
    [[ -n ${STAGE_STATUS[$stage]:-} ]] || fail "Checkpoint is missing stage ${stage}."
  done
  STATE_INITIALIZED=1
}

reset_stages_from() {
  local start=$1 stage found=0
  for stage in "${STAGES[@]}"; do
    if [[ "$stage" == "$start" ]]; then
      found=1
    fi
    if ((found)); then
      STAGE_STATUS[$stage]='pending'
    fi
  done
  ((found)) || fail "Unknown installer stage: ${start}"
}

on_error() {
  local status=$1
  trap - ERR
  if ((STATE_INITIALIZED)); then
    printf '\nInstaller stopped with status %s.\n' "$status" >&2
    if [[ -f "$STATE_FILE" ]]; then
      printf 'Checkpoint: %s\n' "$STATE_FILE" >&2
      printf 'After fixing the reported problem, continue with: sudo bash %s --resume\n' \
        "${BASH_SOURCE[0]}" >&2
    else
      printf 'The checkpoint could not be saved. Inspect the installation paths before retrying.\n' >&2
    fi
  fi
  exit "$status"
}

on_signal() {
  local status=$1 signal=$2
  trap - ERR INT TERM
  if [[ -n "$CURRENT_STAGE" ]]; then
    STAGE_STATUS[$CURRENT_STAGE]='interrupted'
    save_state || printf 'Could not update checkpoint after %s.\n' "$signal" >&2
  fi
  printf '\nInterrupted by %s.\n' "$signal" >&2
  if ((STATE_INITIALIZED)); then
    printf 'After checking the current stage, continue with: sudo bash %s --resume\n' \
      "${BASH_SOURCE[0]}" >&2
  fi
  exit "$status"
}

trap 'on_error $?' ERR
trap 'on_signal 130 INT' INT
trap 'on_signal 143 TERM' TERM

[[ ${EUID} -eq 0 ]] || fail 'Run as root, for example: sudo bash scripts/install-single-node.sh'
[[ -r /etc/os-release ]] || fail 'Cannot identify the operating system.'
# shellcheck disable=SC1091
source /etc/os-release
[[ ${ID,,} == openeuler && ${VERSION_ID:-} == "$OS_VERSION" ]] || \
  fail "Supported OS is openEuler ${OS_VERSION}; detected ${PRETTY_NAME:-unknown}."
[[ $(uname -m) == "$ARCH" ]] || fail "This package supports ${ARCH}; detected $(uname -m)."
[[ -t 0 && -t 1 ]] || fail 'Run from an interactive terminal so vendor prompts remain visible.'
command -v dnf >/dev/null || fail 'dnf is required.'
command -v python3 >/dev/null || fail 'python3 is required.'
command -v sha256sum >/dev/null || fail 'sha256sum is required to verify the package.'
command -v flock >/dev/null || fail 'flock is required to prevent concurrent installations.'
command -v ip >/dev/null || fail 'ip is required to validate the host address.'

if [[ $(uname -r) == *[Mm]icrosoft* || -n ${WSL_INTEROP:-} ]]; then
  IS_WSL=1
  ENVIRONMENT_LABEL='WSL environment'
fi

exec 9>"$LOCK_FILE"
flock -n 9 || fail "Another installer process holds ${LOCK_FILE}."

validate_node_values() {
  [[ "$NODE_NAME" =~ ^[A-Za-z0-9][A-Za-z0-9.-]*$ ]] || fail 'Hostname contains unsupported characters.'
  python3 -c 'import ipaddress,sys; ipaddress.IPv4Address(sys.argv[1])' "$NODE_IP" || \
    fail "Invalid IPv4 address: ${NODE_IP}"
  ip -o -4 address show | awk -v ip="$NODE_IP" '{split($4, a, "/"); if (a[1] == ip) found=1} END {exit !found}' || \
    fail "${NODE_IP} is not assigned to a local interface."

  local hosts_conflict
  hosts_conflict=$(awk -v ip="$NODE_IP" -v host="$NODE_NAME" '
    $1 ~ /^#/ || NF < 2 {next}
    {
      has_host=0
      for (i=2; i<=NF; i++) if ($i == host) has_host=1
      if (($1 == ip && !has_host) || (has_host && $1 != ip)) {print; exit}
    }
  ' /etc/hosts)
  [[ -z "$hosts_conflict" ]] || fail "Conflicting /etc/hosts entry: ${hosts_conflict}. Resolve it before installing."
}

default_ip() {
  local address
  address=$(ip -4 route get 1.1.1.1 2>/dev/null | awk '{for (i=1; i<=NF; i++) if ($i == "src") {print $(i+1); exit}}')
  printf '%s' "${address:-$(hostname -I 2>/dev/null | awk '{print $1}')}"
}

if [[ "$MODE" == resume ]]; then
  [[ -d "$INSTALL_ROOT" && ! -L "$INSTALL_ROOT" ]] || fail "Installation directory not found: ${INSTALL_ROOT}"
  load_state
  [[ "$NODE_NAME" == "$(hostname -s)" ]] || \
    fail "Checkpoint hostname ${NODE_NAME} does not match the current hostname $(hostname -s)."
  validate_node_values
  info 'Resume saved installation'
  printf '  Node:           %s (%s)\n  Package path:   %s\n  Cluster path:   %s\n' \
    "$NODE_NAME" "$NODE_IP" "$INSTALL_ROOT" "$CLUSTER_ROOT"
  if [[ -n "$RETRY_STAGE" ]]; then
    case "${STAGE_STATUS[$RETRY_STAGE]}" in
      failed|interrupted|running|done) ;;
      *) fail "Stage ${RETRY_STAGE} is not eligible for an explicit retry (${STAGE_STATUS[$RETRY_STAGE]})."
         ;;
    esac
    reset_stages_from "$RETRY_STAGE"
    save_state
    printf '  Explicit retry: %s\n' "$RETRY_STAGE"
  else
    printf '  Retry behavior: failed/interrupted vendor stages require --retry-stage.\n'
  fi
  read -r -p 'Continue? [y/N] ' CONFIRM
  [[ "$CONFIRM" =~ ^[Yy]$ ]] || exit 0
else
  [[ ! -e "$INSTALL_ROOT" ]] || \
    fail "${INSTALL_ROOT} already exists; inspect it, then use --resume only if it contains this installer's checkpoint."
  [[ ! -e "$CLUSTER_ROOT" ]] || \
    fail "${CLUSTER_ROOT} already exists; refusing to overwrite an existing openGauss installation."

  DEFAULT_HOST=$(hostname -s)
  DEFAULT_IP=$(default_ip)
  [[ -n "$DEFAULT_HOST" && -n "$DEFAULT_IP" ]] || fail 'Could not detect a hostname and IPv4 address.'

  read -r -p "Current short hostname [${DEFAULT_HOST}]: " NODE_NAME
  NODE_NAME=${NODE_NAME:-$DEFAULT_HOST}
  [[ "$NODE_NAME" == "$DEFAULT_HOST" ]] || fail "Set the host hostname to ${NODE_NAME} before installing; this script does not change hostnames."

  read -r -p "IPv4 address assigned to this host [${DEFAULT_IP}]: " NODE_IP
  NODE_IP=${NODE_IP:-$DEFAULT_IP}
  validate_node_values

  info 'Review installation plan'
  printf '  OS:             %s\n  Architecture:   %s\n  openGauss:      %s Enterprise\n  Node:           %s (%s)\n  Port:           %s\n  Package path:   %s\n  Cluster path:   %s\n' \
    "$PRETTY_NAME" "$ARCH" "$OPENGAUSS_VERSION" "$NODE_NAME" "$NODE_IP" "$PORT" "$INSTALL_ROOT" "$CLUSTER_ROOT"
  printf '  Environment:      %s\n  SELinux/firewalld: unchanged\n  sshd_config:       unchanged; SSH keys/services remain operator-managed\n  Hostname/reboot:   unchanged\n  /etc/hosts:        adds the node mapping only if it is missing\n  Password handling: interactive; nothing saved by this script\n' \
    "$ENVIRONMENT_LABEL"
  [[ $IS_WSL -eq 0 ]] || printf '  WSL note:         kernel tuning remains operator-managed\n'
  read -r -p 'Continue? [y/N] ' CONFIRM
  [[ "$CONFIRM" =~ ^[Yy]$ ]] || exit 0

  install -d -m 0755 "$INSTALL_ROOT"
  for stage in "${STAGES[@]}"; do
    STAGE_STATUS[$stage]='pending'
  done
  STATE_INITIALIZED=1
  save_state
fi

readonly PACKAGE_PATH="${INSTALL_ROOT}/${PACKAGE_NAME}"
readonly SERVER_ARCHIVE="${INSTALL_ROOT}/openGauss-Server-${OPENGAUSS_VERSION}-openEuler${OS_VERSION}-${ARCH}.tar.bz2"
readonly OM_ARCHIVE="${INSTALL_ROOT}/openGauss-OM-${OPENGAUSS_VERSION}-openEuler${OS_VERSION}-${ARCH}.tar.gz"
readonly CM_ARCHIVE="${INSTALL_ROOT}/openGauss-CM-${OPENGAUSS_VERSION}-openEuler${OS_VERSION}-${ARCH}.tar.gz"
readonly PREINSTALL="${INSTALL_ROOT}/script/gs_preinstall"
readonly GS_INSTALL="${INSTALL_ROOT}/script/gs_install"
readonly GS_OM="${CLUSTER_ROOT}/om/script/gs_om"
readonly INSTALLER_GS_INSTALL="${CLUSTER_ROOT}/om/script/gs_install"

checksum_matches() {
  [[ -f "$1" ]] && printf '%s  %s\n' "$PACKAGE_SHA256" "$1" | sha256sum --check --status -
}

has_libaio() {
  ldconfig -p 2>/dev/null | awk '/libaio\.so/ {found=1} END {exit !found}'
}

check_vendor_readiness() {
  local service
  command -v systemctl >/dev/null || {
    printf 'systemctl is required; initialize systemd for this openEuler environment.\n' >&2
    return 1
  }
  if ((IS_WSL)) && ! systemctl show-environment >/dev/null 2>&1; then
    printf 'WSL systemd is not running. Enable systemd in /etc/wsl.conf, restart the distribution, then resume.\n' >&2
    return 1
  fi
  [[ -x /usr/sbin/sshd ]] || {
    printf 'OpenSSH server is missing; install openssh-server.\n' >&2
    return 1
  }
  if ! /usr/sbin/sshd -t; then
    printf 'sshd is not ready. Review the error above; if host keys are missing, generate them with `ssh-keygen -A`.\n' >&2
    printf 'Then start the service explicitly with `systemctl enable --now sshd` and resume.\n' >&2
    return 1
  fi
  for service in sshd crond; do
    if ! systemctl is-active --quiet "$service"; then
      printf 'Service %s is not active. Start it explicitly with `systemctl enable --now %s`, then resume.\n' \
        "$service" "$service" >&2
      return 1
    fi
  done
  [[ -x /usr/bin/crontab ]] || {
    printf '/usr/bin/crontab is missing; install the cronie package, then resume.\n' >&2
    return 1
  }
  command -v numactl >/dev/null || { printf 'numactl is missing; install it, then resume.\n' >&2; return 1; }
  command -v java >/dev/null || { printf 'Java is missing; install java-1.8.0-openjdk-headless, then resume.\n' >&2; return 1; }
  command -v odbcinst >/dev/null || { printf 'unixODBC is missing; install it, then resume.\n' >&2; return 1; }
  has_libaio || {
    printf 'libaio is missing from the dynamic linker cache; install libaio and run ldconfig, then resume.\n' >&2
    return 1
  }
}

stage_valid() {
  case "$1" in
    dependencies)
      command -v curl >/dev/null && command -v tar >/dev/null && command -v bzip2 >/dev/null &&
        command -v numactl >/dev/null && command -v java >/dev/null && command -v odbcinst >/dev/null &&
        [[ -x /usr/bin/crontab ]] && rpm -q openblas >/dev/null 2>&1 && has_libaio
      ;;
    download)
      checksum_matches "$PACKAGE_PATH"
      ;;
    extract)
      [[ -x "$PREINSTALL" && -x "$GS_INSTALL" && -f "$SERVER_ARCHIVE" && -f "$OM_ARCHIVE" ]]
      ;;
    configure)
      [[ -f "${INSTALL_ROOT}/cluster_config.xml" ]] &&
        grep -Fq "name=\"nodeNames\" value=\"${NODE_NAME}\"" "${INSTALL_ROOT}/cluster_config.xml" &&
        grep -Fq "name=\"backIp1s\" value=\"${NODE_IP}\"" "${INSTALL_ROOT}/cluster_config.xml"
      ;;
    readiness)
      check_vendor_readiness
      ;;
    preinstall)
      [[ -x "$INSTALLER_GS_INSTALL" ]]
      ;;
    install)
      [[ -x "$GS_OM" ]]
      ;;
    verify)
      local status_output
      status_output=$(su - omm -c "${GS_OM} -t status --detail") || return 1
      grep -Eq '^cluster_state[[:space:]]*:[[:space:]]*Normal$' <<<"$status_output"
      ;;
    *)
      return 1
      ;;
  esac
}

install_dependencies() {
  dnf install -y curl tar bzip2 openblas numactl unixODBC \
    java-1.8.0-openjdk-headless cronie libaio openssh-server || return $?
  command -v curl >/dev/null || { printf 'curl was not found after dependency installation.\n' >&2; return 1; }
}

download_package() {
  local partial="${PACKAGE_PATH}.part"
  if [[ -e "$PACKAGE_PATH" ]]; then
    if checksum_matches "$PACKAGE_PATH"; then
      return 0
    fi
    printf 'Existing package has an unexpected checksum; refusing to overwrite %s.\n' "$PACKAGE_PATH" >&2
    return 1
  fi
  [[ -e "$partial" ]] || : > "$partial"
  if checksum_matches "$partial"; then
    mv -f -- "$partial" "$PACKAGE_PATH"
    return 0
  fi
  curl --fail --location --retry 5 --retry-all-errors --retry-delay 2 \
    --continue-at - --output "$partial" "$PACKAGE_URL" || return $?
  if ! checksum_matches "$partial"; then
    rm -f -- "$partial"
    printf 'Package checksum mismatch; the incomplete download was removed. Check the URL and retry.\n' >&2
    return 1
  fi
  mv -f -- "$partial" "$PACKAGE_PATH"
}

extract_packages() {
  if [[ ! -f "$SERVER_ARCHIVE" || ! -f "$OM_ARCHIVE" ]]; then
    tar -xzf "$PACKAGE_PATH" -C "$INSTALL_ROOT" || return $?
  fi
  [[ -f "$SERVER_ARCHIVE" ]] || {
    printf 'Expected server archive not found: %s\n' "$SERVER_ARCHIVE" >&2
    return 1
  }
  [[ -f "$OM_ARCHIVE" ]] || {
    printf 'Expected management archive not found: %s\n' "$OM_ARCHIVE" >&2
    return 1
  }
  tar -xjf "$SERVER_ARCHIVE" -C "$INSTALL_ROOT" || return $?
  tar -xzf "$OM_ARCHIVE" -C "$INSTALL_ROOT" || return $?
  if [[ -f "$CM_ARCHIVE" ]]; then
    tar -xzf "$CM_ARCHIVE" -C "$INSTALL_ROOT" || return $?
  fi
  if [[ -r "${SCRIPT_DIR}/repair-dhcp-ip.sh" ]]; then
    install -m 0750 "${SCRIPT_DIR}/repair-dhcp-ip.sh" "${INSTALL_ROOT}/repair-dhcp-ip.sh" || return $?
  fi
  [[ -x "$PREINSTALL" ]] || {
    printf 'Management tool not found or not executable: %s\n' "$PREINSTALL" >&2
    return 1
  }
  [[ -x "$GS_INSTALL" ]] || {
    printf 'Management tool not found or not executable: %s\n' "$GS_INSTALL" >&2
    return 1
  }
}

configure_cluster() {
  local xml_file="${INSTALL_ROOT}/cluster_config.xml"
  local tmp

  if ! awk -v ip="$NODE_IP" -v host="$NODE_NAME" \
    '$1 == ip {for (i=2; i<=NF; i++) if ($i == host) found=1} END {exit !found}' /etc/hosts; then
    printf '%s %s\n' "$NODE_IP" "$NODE_NAME" >> /etc/hosts || return $?
  fi
  tmp=$(mktemp "${xml_file}.XXXXXX") || return 1
  cat > "$tmp" <<XML || { rm -f -- "$tmp"; return 1; }
<?xml version="1.0" encoding="UTF-8"?>
<ROOT>
  <CLUSTER>
    <PARAM name="clusterName" value="hcieLab" />
    <PARAM name="nodeNames" value="${NODE_NAME}" />
    <PARAM name="gaussdbAppPath" value="/opt/huawei/install/app" />
    <PARAM name="gaussdbLogPath" value="/var/log/omm" />
    <PARAM name="gaussdbToolPath" value="/opt/huawei/install/om" />
    <PARAM name="corePath" value="/opt/huawei/install/corefile" />
    <PARAM name="clusterType" value="single-inst" />
    <PARAM name="backIp1s" value="${NODE_IP}" />
  </CLUSTER>
  <DEVICELIST>
    <DEVICE sn="${NODE_NAME}">
      <PARAM name="name" value="${NODE_NAME}" />
      <PARAM name="azName" value="AZ1" />
      <PARAM name="azPriority" value="1" />
      <PARAM name="backIp1" value="${NODE_IP}" />
      <PARAM name="sshIp1" value="${NODE_IP}" />
      <PARAM name="dataNum" value="1" />
      <PARAM name="dataPortBase" value="${PORT}" />
      <PARAM name="dataNode1" value="/opt/huawei/install/data/dn" />
      <PARAM name="dataNode1_syncNum" value="0" />
    </DEVICE>
  </DEVICELIST>
</ROOT>
XML
  chmod 0644 "$tmp" || { rm -f -- "$tmp"; return 1; }
  mv -f -- "$tmp" "$xml_file"
}

run_preinstall() {
  printf 'Read every vendor prompt. The skip flags leave OS tuning and hostname changes under your control.\n'
  python3 "$PREINSTALL" -U omm -G dbgrp -X "${INSTALL_ROOT}/cluster_config.xml" \
    --skip-os-set --skip-hostname-set --delete-root-trust
}

run_install() {
  printf 'Enter and confirm the database password in the vendor prompt; this script does not store it.\n'
  su - omm -c "${GS_INSTALL} -X ${INSTALL_ROOT}/cluster_config.xml"
}

run_verify() {
  local cluster_status
  cluster_status=$(su - omm -c "${GS_OM} -t status --detail") || {
    printf 'Could not read cluster status.\n' >&2
    return 1
  }
  printf '%s\n' "$cluster_status"
  grep -Eq '^cluster_state[[:space:]]*:[[:space:]]*Normal$' <<<"$cluster_status" || {
    printf 'The cluster did not report Normal state; inspect vendor output and logs before retrying.\n' >&2
    return 1
  }
}

run_stage() {
  local stage=$1 function=$2 status
  if [[ ${STAGE_STATUS[$stage]} == done ]]; then
    if stage_valid "$stage"; then
      printf '\n==> Skip verified stage: %s\n' "$stage"
      return 0
    fi
    case "$stage" in
      preinstall|install)
        fail "Completed vendor stage ${stage} no longer validates. Inspect it, then use --resume --retry-stage ${stage} only if retrying is safe."
        ;;
      configure)
        if [[ ${STAGE_STATUS[preinstall]} != pending || ${STAGE_STATUS[install]} != pending ]]; then
          fail 'Cluster configuration no longer matches the checkpoint after vendor setup; inspect the installation before proceeding.'
        fi
        ;;
    esac
    printf 'Previously completed stage %s no longer validates; repeating that stage.\n' "$stage" >&2
  elif [[ "$stage" == preinstall || "$stage" == install ]]; then
    case "${STAGE_STATUS[$stage]}" in
      failed|interrupted|running)
        [[ "$RETRY_STAGE" == "$stage" ]] || \
          fail "Vendor stage ${stage} may have left partial state. Inspect the error and host, then use --resume --retry-stage ${stage} to retry deliberately."
        ;;
    esac
  fi

  CURRENT_STAGE=$stage
  STAGE_STATUS[$stage]='running'
  save_state
  printf '\n==> %s\n' "$stage"
  if "$function"; then
    STAGE_STATUS[$stage]='done'
    CURRENT_STAGE=''
    save_state
  else
    status=$?
    STAGE_STATUS[$stage]='failed'
    CURRENT_STAGE=''
    save_state
    printf 'Stage %s failed. Its checkpoint is saved.\n' "$stage" >&2
    return "$status"
  fi
}

run_stage dependencies install_dependencies
run_stage download download_package
run_stage extract extract_packages
run_stage configure configure_cluster
run_stage readiness check_vendor_readiness
run_stage preinstall run_preinstall
run_stage install run_install
run_stage verify run_verify

cat <<DONE

Installation completed. Connect as omm with:
  gsql -d postgres -p ${PORT}

Cluster XML: ${INSTALL_ROOT}/cluster_config.xml
Installer checkpoint: ${STATE_FILE}
If this host uses DHCP, reserve ${NODE_IP} before relying on the database address.
DONE
