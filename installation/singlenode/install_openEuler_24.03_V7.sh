#!/usr/bin/env bash
# Interactive single-node openGauss 7.0.0 installer for openEuler 24.03 x86_64.
set -Eeuo pipefail

VERSION=7.0.0
PKG_NAME="openGauss-All-${VERSION}-openEuler24.03-x86_64.tar.gz"
PKG_URL="https://opengauss.obs.cn-south-1.myhuaweicloud.com/${VERSION}/openEuler24.03/x86_64/${PKG_NAME}"
PKG_SHA256=12a0242549b628a4feba242616cf945b682f3cacecf11d7d86a92107a31c8470
BASE_DIR="/opt/hcie-opengauss/${VERSION}"
PORT=15400

fail() { echo "ERROR: $*" >&2; exit 1; }

[[ ${EUID} -eq 0 ]] || fail "Run this script as root."
grep -q 'openEuler' /etc/os-release || fail "This installer supports openEuler 24.03 only."
grep -q '24\.03' /etc/os-release || fail "This installer supports openEuler 24.03 only."
[[ $(uname -m) == x86_64 ]] || fail "This package is for x86_64."
[[ -t 0 && -t 1 ]] || fail "Run from an interactive terminal; installer prompts require a TTY."

if [[ -e "$BASE_DIR" ]]; then
  fail "$BASE_DIR already exists. Move or remove it only after checking whether it contains a database."
fi

DEFAULT_HOST=$(hostname -s)
DEFAULT_IP=$(ip -4 route get 1.1.1.1 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="src") {print $(i+1); exit}}')
DEFAULT_IP=${DEFAULT_IP:-$(hostname -I | awk '{print $1}')}
read -r -p "Node hostname [$DEFAULT_HOST]: " NODE_NAME
NODE_NAME=${NODE_NAME:-$DEFAULT_HOST}
read -r -p "Node IPv4 address [$DEFAULT_IP]: " NODE_IP
NODE_IP=${NODE_IP:-$DEFAULT_IP}
[[ "$NODE_NAME" =~ ^[A-Za-z0-9.-]+$ ]] || fail "Use a hostname containing only letters, digits, dots or hyphens."
[[ "$NODE_IP" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]] || fail "Enter a valid IPv4 address."

cat <<INFO

openGauss ${VERSION}, single node
OS: openEuler 24.03 x86_64
Node: ${NODE_NAME} (${NODE_IP})
Port: ${PORT}
Install directory: ${BASE_DIR}

The installer will download and checksum-verify the official package, install
OS dependencies, extract it, write a cluster XML file, then run gs_preinstall
and gs_install interactively. It will not disable SELinux or firewalld, change
your hostname, reboot the host or set any database password for you.
INFO
read -r -p "Continue? [y/N] " CONFIRM
[[ "$CONFIRM" =~ ^[Yy]$ ]] || exit 0

command -v dnf >/dev/null || fail "dnf is required."
dnf install -y curl tar bzip2 openblas

install -d -m 0755 "$BASE_DIR"
cd "$BASE_DIR"
curl -fL --retry 3 "$PKG_URL" -o "$PKG_NAME"
echo "${PKG_SHA256}  ${PKG_NAME}" | sha256sum --check -

# The all-in-one bundle contains the database and OM archives. Extract the
# nested package archives without altering their source files.
tar -xzf "$PKG_NAME"
while IFS= read -r -d '' archive; do
  case "$archive" in
    *.tar.bz2) tar -xjf "$archive" -C "$BASE_DIR" ;;
    *om*.tar.gz|*OM*.tar.gz) tar -xzf "$archive" -C "$BASE_DIR" ;;
  esac
done < <(find "$BASE_DIR" -maxdepth 2 -type f \( -name '*.tar.bz2' -o -iname '*om*.tar.gz' \) -print0)

PREINSTALL=$(find "$BASE_DIR" -type f -name gs_preinstall -print -quit)
[[ -n "$PREINSTALL" ]] || fail "Could not find gs_preinstall in the extracted archives. Inspect $BASE_DIR."
XML_FILE="$BASE_DIR/cluster_config.xml"

# Add a hosts entry only when the exact address/name mapping is absent.
if ! awk -v ip="$NODE_IP" -v name="$NODE_NAME" '$1==ip {for(i=2;i<=NF;i++) if($i==name) found=1} END{exit !found}' /etc/hosts; then
  printf '%s %s\n' "$NODE_IP" "$NODE_NAME" >> /etc/hosts
fi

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

# Keep the product's own prompts visible; never pipe blanket confirmations.
printf '\nStarting gs_preinstall. Read and answer each prompt in this terminal.\n'
python3 "$PREINSTALL" -U omm -G dbgrp -X "$XML_FILE" --skip-os-set --skip-hostname-set

GS_INSTALL=$(find "$BASE_DIR" -type f -name gs_install -print -quit)
[[ -n "$GS_INSTALL" ]] || fail "Could not find gs_install after pre-install. Inspect $BASE_DIR and its logs."
install -d -o omm -g dbgrp /opt/huawei/install/data

printf '\nStarting gs_install as omm. Enter and confirm the database password when prompted.\n'
echo "The V7 installer rejected passwords longer than 15 characters on the tested setup; use a strong password of 8-15 characters."
su - omm -c "'$GS_INSTALL' -X '$XML_FILE'"

GS_OM=$(find /opt/huawei/install/om /opt/huawei/install/app -type f -name gs_om -print -quit 2>/dev/null || true)
if [[ -n "$GS_OM" ]]; then
  printf '\nCluster status:\n'
  su - omm -c "'$GS_OM' -t status --detail" || true
fi
cat <<DONE

Installation commands:
  su - omm
  gsql -d postgres -p ${PORT}

Package and cluster XML: ${BASE_DIR}
For DHCP systems, reserve the selected address or update the cluster configuration
and regenerate static configuration if the address changes.
DONE
