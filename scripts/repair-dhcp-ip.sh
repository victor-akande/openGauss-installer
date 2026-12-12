#!/usr/bin/env bash
# Repair the single-node openGauss V7 configuration after a DHCP address change.
set -Eeuo pipefail
IFS=$'\n\t'
umask 077

readonly CONFIG_FILE='/opt/hcie-opengauss/v7.0.0/cluster_config.xml'
readonly DATA_FALLBACK='/opt/huawei/install/data/dn'
readonly GS_OM='/opt/huawei/install/om/script/gs_om'
readonly GS_CTL='/opt/huawei/install/app/bin/gs_ctl'
readonly LOCK_FILE='/run/lock/opengauss-dhcp-ip-repair.lock'

INTERFACE=''
IP_OVERRIDE=''
DRY_RUN=0

usage() {
  cat <<'USAGE'
Usage: repair-dhcp-ip.sh [--dry-run] [--interface NAME] [--ip ADDRESS]

By default, selects the IPv4 source address used by the host's default route.
Use --interface when the database NIC is not the default-route NIC. Use --ip
only when that interface has more than one global IPv4 address.

The script backs up the cluster XML, /etc/hosts, postgresql.conf and pg_hba.conf,
stops the local node cleanly if it is running, updates the node IP, regenerates
the OM static configuration, starts openGauss and checks that the cluster is Normal.
USAGE
}

fail() {
  printf 'ERROR: %s\n' "$*" >&2
  exit 1
}

while (($#)); do
  case "$1" in
    --dry-run)
      DRY_RUN=1
      shift
      ;;
    --interface)
      (($# >= 2)) || fail '--interface requires a NIC name.'
      INTERFACE=$2
      shift 2
      ;;
    --ip)
      (($# >= 2)) || fail '--ip requires an IPv4 address.'
      IP_OVERRIDE=$2
      shift 2
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      usage >&2
      fail "Unknown option: $1"
      ;;
  esac
done

[[ ${EUID} -eq 0 ]] || fail 'Run as root, for example: sudo bash scripts/repair-dhcp-ip.sh'
for command in ip python3 su cp mktemp flock; do
  command -v "$command" >/dev/null || fail "Required command not found: ${command}"
done
exec 9>"$LOCK_FILE"
flock -n 9 || fail "Another DHCP IP repair is already running (${LOCK_FILE})."
[[ -r "$CONFIG_FILE" ]] || fail "Cluster XML not found: ${CONFIG_FILE}"
[[ -x "$GS_OM" ]] || fail "gs_om not found: ${GS_OM}"
[[ -x "$GS_CTL" ]] || fail "gs_ctl not found: ${GS_CTL}"
[[ -r /etc/hosts ]] || fail 'Cannot read /etc/hosts.'

ROUTE_INFO=$(ip -4 route get 1.1.1.1 2>/dev/null | head -n 1 || true)
ROUTE_DEVICE=$(awk '{for (i=1; i<=NF; i++) if ($i == "dev") {print $(i+1); exit}}' <<<"$ROUTE_INFO")
ROUTE_SOURCE=$(awk '{for (i=1; i<=NF; i++) if ($i == "src") {print $(i+1); exit}}' <<<"$ROUTE_INFO")

if [[ -z "$INTERFACE" ]]; then
  INTERFACE=$ROUTE_DEVICE
fi
if [[ -z "$INTERFACE" ]]; then
  mapfile -t GLOBAL_INTERFACES < <(ip -o -4 address show scope global | awk '{name=$2; sub(/@.*/, "", name); print name}' | sort -u)
  ((${#GLOBAL_INTERFACES[@]} == 1)) || fail 'Cannot choose a NIC from the routing table; rerun with --interface NIC_NAME.'
  INTERFACE=${GLOBAL_INTERFACES[0]}
fi
[[ "$INTERFACE" =~ ^[A-Za-z0-9_.:@-]+$ ]] || fail "Invalid interface name: ${INTERFACE}"
ip link show dev "$INTERFACE" >/dev/null 2>&1 || fail "Network interface not found: ${INTERFACE}"

mapfile -t INTERFACE_IPS < <(ip -o -4 address show dev "$INTERFACE" scope global | awk '{split($4, a, "/"); if (a[1] !~ /^(127\.|169\.254\.)/) print a[1]}' | sort -u)
((${#INTERFACE_IPS[@]} > 0)) || fail "No global IPv4 address is assigned to ${INTERFACE}."

if [[ -n "$IP_OVERRIDE" ]]; then
  python3 -c 'import ipaddress,sys; ipaddress.IPv4Address(sys.argv[1])' "$IP_OVERRIDE" || fail "Invalid IPv4 address: ${IP_OVERRIDE}"
  NEW_IP=$IP_OVERRIDE
  printf '%s\n' "${INTERFACE_IPS[@]}" | grep -Fxq "$NEW_IP" || fail "${NEW_IP} is not assigned to ${INTERFACE}."
elif [[ "$ROUTE_DEVICE" == "$INTERFACE" && -n "$ROUTE_SOURCE" ]] && printf '%s\n' "${INTERFACE_IPS[@]}" | grep -Fxq "$ROUTE_SOURCE"; then
  NEW_IP=$ROUTE_SOURCE
elif ((${#INTERFACE_IPS[@]} == 1)); then
  NEW_IP=${INTERFACE_IPS[0]}
else
  fail "${INTERFACE} has multiple IPv4 addresses. Rerun with --ip ADDRESS to select the database address."
fi

CLUSTER_META=$(python3 - "$CONFIG_FILE" <<'PY'
import ipaddress
import re
import sys
import xml.etree.ElementTree as ET

path = sys.argv[1]
root = ET.parse(path).getroot()
cluster = root.find("CLUSTER")
devices = root.findall("./DEVICELIST/DEVICE")
if cluster is None or len(devices) != 1:
    raise SystemExit("Expected a single-node cluster XML.")

def value(parent, name):
    for param in parent.findall("PARAM"):
        if param.get("name") == name:
            return (param.get("value") or "").strip()
    raise SystemExit(f"Missing XML parameter: {name}")

node_names = value(cluster, "nodeNames").split(",")
if len(node_names) != 1 or not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9.-]*", node_names[0].strip()):
    raise SystemExit("This repair script supports one node with a short DNS-safe hostname.")
node = node_names[0].strip()
old_ips = value(cluster, "backIp1s").split(",")
if len(old_ips) != 1:
    raise SystemExit("Expected one backIp1s address in single-node XML.")
old_ip = str(ipaddress.IPv4Address(old_ips[0].strip()))
device = devices[0]
if (value(device, "name") != node or value(device, "backIp1") != old_ip or
        value(device, "sshIp1") != old_ip):
    raise SystemExit("Node name/IP fields in the XML do not match the expected single-node layout.")
data_dir = value(device, "dataNode1")
if "," in data_dir or not re.fullmatch(r"/[A-Za-z0-9._/-]+", data_dir):
    raise SystemExit("Expected one absolute dataNode1 path without shell-special characters.")
print(f"{node}\t{old_ip}\t{data_dir}")
PY
) || fail 'Could not read the single-node cluster configuration.'
IFS=$'\t' read -r NODE_NAME OLD_IP DATA_DIR <<<"$CLUSTER_META"
[[ "$DATA_DIR" == "$DATA_FALLBACK" ]] || fail "Unexpected data directory in XML: ${DATA_DIR}"
[[ "$(hostname -s)" == "$NODE_NAME" ]] || fail "Host name $(hostname -s) does not match cluster node ${NODE_NAME}."

POSTGRESQL_CONF="${DATA_DIR}/postgresql.conf"
PG_HBA_CONF="${DATA_DIR}/pg_hba.conf"
for file in "$POSTGRESQL_CONF" "$PG_HBA_CONF"; do
  [[ -f "$file" && -r "$file" && -w "$file" ]] || fail "Configuration file is missing or inaccessible: ${file}"
done

printf 'Detected interface: %s\n' "$INTERFACE"
printf 'Current configured address: %s\n' "$OLD_IP"
printf 'Address on selected interface: %s\n' "$NEW_IP"
printf 'Node: %s; data directory: %s\n' "$NODE_NAME" "$DATA_DIR"

ALREADY_HEALTHY=0
if [[ "$OLD_IP" == "$NEW_IP" ]]; then
  CURRENT_STATUS=$(su - omm -c "${GS_OM} -t status --detail" 2>&1 || true)
  if grep -Eq '^cluster_state[[:space:]]*:[[:space:]]*Normal$' <<<"$CURRENT_STATUS" && grep -Fq "$NEW_IP" <<<"$CURRENT_STATUS"; then
    ALREADY_HEALTHY=1
  fi
fi

if ((DRY_RUN)); then
  if ((ALREADY_HEALTHY)); then
    printf '\nDry run only. The address and healthy cluster already match; no changes are needed.\n'
    exit 0
  fi
  printf '\nDry run only. Would back up and update:\n  %s\n  /etc/hosts\n  %s\n  %s\n' \
    "$CONFIG_FILE" "$POSTGRESQL_CONF" "$PG_HBA_CONF"
  printf 'Then stop the local node if running, run gs_om generateconf --distribute, start the cluster, and verify status.\n'
  exit 0
fi

if ((ALREADY_HEALTHY)); then
  printf 'The configuration and running cluster already use %s on %s. No repair needed.\n' "$NEW_IP" "$INTERFACE"
  exit 0
fi

if [[ -t 0 ]]; then
  read -r -p 'This will briefly stop openGauss. Type REPAIR to continue: ' CONFIRM
  [[ "$CONFIRM" == REPAIR ]] || { printf 'No changes made.\n'; exit 0; }
else
  fail 'Run interactively; the repair requires confirmation before stopping the database.'
fi

BACKUP_ROOT='/var/backups'
mkdir -p -- "$BACKUP_ROOT" || fail "Could not create backup directory: ${BACKUP_ROOT}"
BACKUP_DIR=$(mktemp -d "${BACKUP_ROOT}/opengauss-dhcp-repair.XXXXXX") || fail "Could not create a protected backup directory under ${BACKUP_ROOT}."
chmod 0700 "$BACKUP_DIR"
cp -a /etc/hosts "$CONFIG_FILE" "$POSTGRESQL_CONF" "$PG_HBA_CONF" "$BACKUP_DIR/"
printf 'Backup saved at %s\n' "$BACKUP_DIR"

GS_CTL_STATUS=$(su - omm -c "'${GS_CTL}' status -D '${DATA_DIR}'" 2>&1 || true)
if grep -qi 'server is running' <<<"$GS_CTL_STATUS"; then
  printf '%s\n' "$GS_CTL_STATUS"
  printf 'Stopping openGauss cleanly...\n'
  su - omm -c "'${GS_CTL}' stop -D '${DATA_DIR}' -m fast" || \
    fail "Could not stop openGauss. No configuration files were changed; backup: ${BACKUP_DIR}"
elif grep -Eqi 'no server running|server is not running|server is stopped|not running' <<<"$GS_CTL_STATUS"; then
  printf 'Database process is already stopped.\n'
else
  fail "Could not determine local database status safely: ${GS_CTL_STATUS}"
fi

if ! python3 - "$CONFIG_FILE" "$POSTGRESQL_CONF" "$PG_HBA_CONF" /etc/hosts "$NODE_NAME" "$OLD_IP" "$NEW_IP" <<'PY'
import ipaddress
import os
import re
import stat
import sys
import tempfile
import xml.etree.ElementTree as ET

xml_path, pg_path, hba_path, hosts_path, node, old_ip, new_ip = sys.argv[1:]
old_ip = str(ipaddress.IPv4Address(old_ip))
new_ip = str(ipaddress.IPv4Address(new_ip))
address_pattern = re.compile(rf"(?<![0-9.]){re.escape(old_ip)}(?![0-9.])")

def atomic_write(path, data):
    original = os.stat(path)
    directory = os.path.dirname(path)
    fd, temporary = tempfile.mkstemp(prefix=".dhcp-ip-repair.", dir=directory)
    try:
        mode = stat.S_IMODE(original.st_mode)
        if isinstance(data, str):
            with os.fdopen(fd, "w", encoding="utf-8", newline="") as stream:
                stream.write(data)
                stream.flush()
                os.fsync(stream.fileno())
        else:
            with os.fdopen(fd, "wb") as stream:
                stream.write(data)
                stream.flush()
                os.fsync(stream.fileno())
        os.chown(temporary, original.st_uid, original.st_gid)
        os.chmod(temporary, mode)
        os.replace(temporary, path)
    finally:
        if os.path.exists(temporary):
            os.unlink(temporary)

def update_hosts(path):
    lines = open(path, encoding="utf-8").read().splitlines(keepends=True)
    found = False
    output = []
    for line in lines:
        content, marker, comment = line.partition("#")
        fields = content.split()
        if len(fields) < 2 or node not in fields[1:]:
            output.append(line)
            continue
        current = str(ipaddress.IPv4Address(fields[0]))
        if current in (old_ip, new_ip):
            fields[0] = new_ip
            found = True
            ending = "\n" if line.endswith("\n") else ""
            output.append("\t".join(fields) + ("\t#" + comment.rstrip("\n") if marker else "") + ending)
        elif ipaddress.IPv4Address(current).is_loopback:
            # Remove only this node alias from a loopback line; retain localhost and other aliases.
            aliases = [alias for alias in fields[1:] if alias != node]
            if aliases:
                ending = "\n" if line.endswith("\n") else ""
                output.append("\t".join([fields[0], *aliases]) + ("\t#" + comment.rstrip("\n") if marker else "") + ending)
        else:
            raise RuntimeError(f"Conflicting /etc/hosts mapping for {node}: {current}")
    if not found:
        output.append(f"{new_ip}\t{node}\n")
    atomic_write(path, "".join(output))

def replace_active_ip(path, required=False):
    lines = open(path, encoding="utf-8").read().splitlines(keepends=True)
    changed = 0
    already_current = False
    for index, line in enumerate(lines):
        if line.lstrip().startswith("#"):
            continue
        if re.search(rf"(?<![0-9.]){re.escape(new_ip)}(?![0-9.])", line):
            already_current = True
        lines[index], count = address_pattern.subn(new_ip, line)
        changed += count
    if required and not changed and not already_current:
        raise RuntimeError(f"No active {old_ip} address found in {path}; refusing an incomplete update")
    atomic_write(path, "".join(lines))

def update_xml(path):
    parser = ET.XMLParser(target=ET.TreeBuilder(insert_comments=True))
    tree = ET.parse(path, parser=parser)
    root = tree.getroot()
    cluster = root.find("CLUSTER")
    devices = root.findall("./DEVICELIST/DEVICE")
    if cluster is None or len(devices) != 1:
        raise RuntimeError("Expected a single-node cluster XML")

    def parameter(parent, name):
        for item in parent.findall("PARAM"):
            if item.get("name") == name:
                return item
        raise RuntimeError(f"Missing XML parameter {name}")

    p = parameter(cluster, "backIp1s")
    device = devices[0]
    values = [p, parameter(device, "backIp1"), parameter(device, "sshIp1")]
    if any((item.get("value") or "").strip() not in (old_ip, new_ip) for item in values):
        raise RuntimeError("XML address fields changed since the preflight check")
    for item in values:
        item.set("value", new_ip)
    ET.indent(tree, space="  ")
    atomic_write(path, ET.tostring(root, encoding="utf-8", xml_declaration=True))

update_hosts(hosts_path)
replace_active_ip(pg_path, required=True)
replace_active_ip(hba_path)
# Update the cluster XML last so a rerun can still discover the stale address
# if any earlier file update fails.
update_xml(xml_path)
PY
then
  fail "Configuration update failed. openGauss remains stopped; inspect the backup at ${BACKUP_DIR} and rerun after resolving the error."
fi

printf 'Regenerating and distributing openGauss static configuration...\n'
su - omm -c "'${GS_OM}' -t generateconf -X '${CONFIG_FILE}' --distribute" || \
  fail "Static configuration generation failed. The updated files and backup are at ${BACKUP_DIR}; fix the reported issue and rerun this script."

printf 'Starting openGauss...\n'
su - omm -c "'${GS_OM}' -t start" || \
  fail "Cluster start failed. The updated files and backup are at ${BACKUP_DIR}; inspect /var/log/omm and rerun after resolving the issue."

CLUSTER_STATUS=$(su - omm -c "'${GS_OM}' -t status --detail") || \
  fail "Could not verify cluster status. The backup is at ${BACKUP_DIR}."
printf '%s\n' "$CLUSTER_STATUS"
grep -Eq '^cluster_state[[:space:]]*:[[:space:]]*Normal$' <<<"$CLUSTER_STATUS" || \
  fail "Cluster did not reach Normal state. The backup is at ${BACKUP_DIR}. Inspect /var/log/omm."
grep -Fq "$NEW_IP" <<<"$CLUSTER_STATUS" || \
  fail "Cluster status does not show ${NEW_IP}. The backup is at ${BACKUP_DIR}."

printf '\nIP repair completed. Database is Normal on %s (%s).\nBackup: %s\n' "$NODE_NAME" "$NEW_IP" "$BACKUP_DIR"
