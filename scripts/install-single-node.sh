#!/usr/bin/env bash
# Interactive single-node openGauss 7.0.0 Enterprise installer.
# Supported target: openEuler 24.03 x86_64.
set -Eeuo pipefail
IFS=$'\n\t'
umask 022

readonly VERSION='7.0.0'
readonly OS_VERSION='24.03'
readonly ARCH='x86_64'
readonly PACKAGE_NAME="openGauss-All-${VERSION}-openEuler${OS_VERSION}-${ARCH}.tar.gz"
readonly PACKAGE_URL="https://opengauss.obs.cn-south-1.myhuaweicloud.com/${VERSION}/openEuler${OS_VERSION}/${ARCH}/${PACKAGE_NAME}"
readonly PACKAGE_SHA256='12a0242549b628a4feba242616cf945b682f3cacecf11d7d86a92107a31c8470'
readonly INSTALL_ROOT="/opt/hcie-opengauss/${VERSION}"
readonly CLUSTER_ROOT='/opt/huawei/install'
readonly PORT='15400'
readonly LOCK_FILE='/run/lock/opengauss-single-node-install.lock'
SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)

fail() {
  printf 'ERROR: %s\n' "$*" >&2
  exit 1
}

info() {
  printf '\n==> %s\n' "$*"
}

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

exec 9>"$LOCK_FILE"
flock -n 9 || fail "Another installer process holds ${LOCK_FILE}."

[[ ! -e "$INSTALL_ROOT" ]] || fail "${INSTALL_ROOT} already exists; inspect it before retrying."
[[ ! -e "$CLUSTER_ROOT" ]] || fail "${CLUSTER_ROOT} already exists; refusing to overwrite an existing openGauss installation."

DEFAULT_HOST=$(hostname -s)
DEFAULT_IP=$(ip -4 route get 1.1.1.1 2>/dev/null | awk '{for (i=1; i<=NF; i++) if ($i == "src") {print $(i+1); exit}}')
DEFAULT_IP=${DEFAULT_IP:-$(hostname -I 2>/dev/null | awk '{print $1}')}
[[ -n "$DEFAULT_HOST" && -n "$DEFAULT_IP" ]] || fail 'Could not detect a hostname and IPv4 address.'

read -r -p "Current short hostname [${DEFAULT_HOST}]: " NODE_NAME
NODE_NAME=${NODE_NAME:-$DEFAULT_HOST}
[[ "$NODE_NAME" == "$DEFAULT_HOST" ]] || fail "Set the host hostname to ${NODE_NAME} before installing; this script does not change hostnames."
[[ "$NODE_NAME" =~ ^[A-Za-z0-9][A-Za-z0-9.-]*$ ]] || fail 'Hostname contains unsupported characters.'

read -r -p "IPv4 address assigned to this host [${DEFAULT_IP}]: " NODE_IP
NODE_IP=${NODE_IP:-$DEFAULT_IP}
python3 -c 'import ipaddress,sys; ipaddress.IPv4Address(sys.argv[1])' "$NODE_IP" || fail "Invalid IPv4 address: ${NODE_IP}"
ip -o -4 address show | awk -v ip="$NODE_IP" '{split($4, a, "/"); if (a[1] == ip) found=1} END {exit !found}' || \
  fail "${NODE_IP} is not assigned to a local interface."

HOSTS_CONFLICT=$(awk -v ip="$NODE_IP" -v host="$NODE_NAME" '
  $1 ~ /^#/ || NF < 2 {next}
  {
    has_host=0
    for (i=2; i<=NF; i++) if ($i == host) has_host=1
    if (($1 == ip && !has_host) || (has_host && $1 != ip)) {print; exit}
  }
' /etc/hosts)
[[ -z "$HOSTS_CONFLICT" ]] || fail "Conflicting /etc/hosts entry: ${HOSTS_CONFLICT}. Resolve it before installing."
[[ ! -e /opt/huawei/install ]] || fail '/opt/huawei/install already exists; inspect the existing installation before continuing.'

info 'Review installation plan'
printf '  OS:             %s\n  Architecture:   %s\n  openGauss:      %s Enterprise\n  Node:           %s (%s)\n  Port:           %s\n  Package path:   %s\n  Cluster path:   %s\n' \
  "$PRETTY_NAME" "$ARCH" "$VERSION" "$NODE_NAME" "$NODE_IP" "$PORT" "$INSTALL_ROOT" "$CLUSTER_ROOT"
printf '  SELinux/firewalld: unchanged\n  sshd_config:       unchanged; vendor preinstall trust cleanup requested\n  Hostname/reboot:   unchanged\n  /etc/hosts:        adds the node mapping only if it is missing\n  Password handling: interactive; nothing saved by this script\n'
read -r -p 'Continue? [y/N] ' CONFIRM
[[ "$CONFIRM" =~ ^[Yy]$ ]] || exit 0

info 'Install operating-system dependencies'
dnf install -y curl tar bzip2 openblas
command -v curl >/dev/null || fail 'curl was not found after dependency installation.'

info 'Download and verify the official openGauss package'
install -d -m 0755 "$INSTALL_ROOT"
if [[ -r "${SCRIPT_DIR}/repair-dhcp-ip.sh" ]]; then
  install -m 0750 "${SCRIPT_DIR}/repair-dhcp-ip.sh" "${INSTALL_ROOT}/repair-dhcp-ip.sh"
fi
PACKAGE_PATH="${INSTALL_ROOT}/${PACKAGE_NAME}"
curl --fail --location --retry 3 --output "$PACKAGE_PATH" "$PACKAGE_URL"
printf '%s  %s\n' "$PACKAGE_SHA256" "$PACKAGE_PATH" | sha256sum --check -

info 'Extract database and management packages'
tar -xzf "$PACKAGE_PATH" -C "$INSTALL_ROOT"
SERVER_ARCHIVE="${INSTALL_ROOT}/openGauss-Server-${VERSION}-openEuler${OS_VERSION}-${ARCH}.tar.bz2"
OM_ARCHIVE="${INSTALL_ROOT}/openGauss-OM-${VERSION}-openEuler${OS_VERSION}-${ARCH}.tar.gz"
[[ -f "$SERVER_ARCHIVE" ]] || fail "Expected server archive not found: ${SERVER_ARCHIVE}"
[[ -f "$OM_ARCHIVE" ]] || fail "Expected management archive not found: ${OM_ARCHIVE}"
tar -xjf "$SERVER_ARCHIVE" -C "$INSTALL_ROOT"
tar -xzf "$OM_ARCHIVE" -C "$INSTALL_ROOT"
CM_ARCHIVE="${INSTALL_ROOT}/openGauss-CM-${VERSION}-openEuler${OS_VERSION}-${ARCH}.tar.gz"
if [[ -f "$CM_ARCHIVE" ]]; then
  tar -xzf "$CM_ARCHIVE" -C "$INSTALL_ROOT"
fi

PREINSTALL="${INSTALL_ROOT}/script/gs_preinstall"
GS_INSTALL="${INSTALL_ROOT}/script/gs_install"
[[ -x "$PREINSTALL" ]] || fail "Management tool not found or not executable: ${PREINSTALL}"
[[ -x "$GS_INSTALL" ]] || fail "Management tool not found or not executable: ${GS_INSTALL}"

if ! awk -v ip="$NODE_IP" -v host="$NODE_NAME" '$1 == ip {for (i=2; i<=NF; i++) if ($i == host) found=1} END {exit !found}' /etc/hosts; then
  printf '%s %s\n' "$NODE_IP" "$NODE_NAME" >> /etc/hosts
fi

XML_FILE="${INSTALL_ROOT}/cluster_config.xml"
cat > "$XML_FILE" <<XML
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
chmod 0644 "$XML_FILE"

info 'Run gs_preinstall as root'
printf 'Read every vendor prompt. The skip flags leave OS tuning and hostname changes under your control.\n'
python3 "$PREINSTALL" -U omm -G dbgrp -X "$XML_FILE" \
  --skip-os-set --skip-hostname-set --delete-root-trust

info 'Run gs_install as omm'
printf 'Enter and confirm the database password in the vendor prompt; this script does not store it.\n'
su - omm -c "${GS_INSTALL} -X ${XML_FILE}"

info 'Verify cluster state'
GS_OM="${CLUSTER_ROOT}/om/script/gs_om"
[[ -x "$GS_OM" ]] || fail "Cannot find cluster status tool: ${GS_OM}"
CLUSTER_STATUS=$(su - omm -c "${GS_OM} -t status --detail") || fail 'Could not read cluster status.'
printf '%s\n' "$CLUSTER_STATUS"
grep -Eq '^cluster_state[[:space:]]*:[[:space:]]*Normal$' <<<"$CLUSTER_STATUS" || \
  fail 'The cluster did not report Normal state; inspect the vendor output and logs.'

cat <<DONE

Installation completed. Connect as omm with:
  gsql -d postgres -p ${PORT}

Cluster XML: ${XML_FILE}
If this host uses DHCP, reserve ${NODE_IP} before relying on the database address.
DONE
