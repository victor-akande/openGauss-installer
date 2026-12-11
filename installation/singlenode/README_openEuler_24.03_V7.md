# openGauss 7.0.0 on openEuler 24.03 (x86_64)

This directory provides two equivalent paths for a reusable single-node lab:

- `install_openEuler_24.03_V7.sh` runs the procedure in one interactive terminal.
- The manual procedure below explains each step and lets you run and inspect each stage yourself.
- `init_openEuler_24.03_V7.sh` optionally applies the runtime kernel, I/O scheduler and transparent huge page settings used on the HCIE lab VM.

The procedure was followed on openEuler 24.03 LTS SP3 x86_64 with openGauss 7.0.0 Enterprise. openGauss V5 packages were not available for this OS build, so this guide uses V7. Commands and feature behavior can differ from V5 instructions in the training material.

## Before you start

- Use a clean lab VM with root access, internet access, at least 8 GB RAM and several GB free under `/opt` (the training VM has 8 vCPU, 30 GiB RAM, and a 50 GB disk).
- Use a stable hostname and IP address. Reserve a DHCP address if applicable; changing an address after installation requires updating cluster configuration and regenerating static configuration.
- Keep SELinux and firewalld enabled unless your own environment policy says otherwise. This procedure does not change either setting.
- Do not reuse the training VM's passwords. `gs_install` asks for the database password interactively. On the tested V7 installer, passwords over 15 characters were rejected; choose a strong 8–15 character value.

## Option A: one-run interactive install

From a terminal on the target host:

```bash
sudo bash install_openEuler_24.03_V7.sh
```

Confirm the detected host name and address. The script downloads the official V7.0.0 openEuler 24.03 x86_64 package and verifies its SHA-256 before extracting it. It installs the `openblas` dependency, generates `cluster_config.xml`, and then starts the vendor pre-install and install tools. Answer their prompts in the terminal; do not feed a blanket `yes` to them.

The script stops if the destination `/opt/hcie-opengauss/7.0.0` already exists, to avoid overwriting an existing lab or database.

## Option B: guided step-by-step install

Run commands as root unless the step says to switch to `omm`.

### 1. Confirm OS, architecture, host and disk

```bash
cat /etc/os-release
uname -m
hostname -s
ip -4 address
ip -4 route
df -h /opt
```

Continue only on openEuler 24.03 x86_64. Decide the stable hostname and IPv4 address for the node. If DHCP is enabled, reserve the address in your DHCP server first.

### 2. Apply optional host tuning

Review the helper before running it:

```bash
less init_openEuler_24.03_V7.sh
sudo bash init_openEuler_24.03_V7.sh
```

It applies runtime values observed on the training VM: TCP keepalive, semaphore/shared memory limits, `mq-deadline` for `/dev/sda`, and transparent huge pages set to `never`. These values reset on reboot. The script does not persist sysctl values or modify firewall, SELinux, hostname, SSH, or swap. Adapt the disk device name and settings to your own host.

### 3. Install the OS dependency and download the official package

```bash
dnf install -y curl tar bzip2 openblas
mkdir -p /opt/hcie-opengauss/7.0.0
cd /opt/hcie-opengauss/7.0.0
curl -fSLO --retry 3 https://opengauss.obs.cn-south-1.myhuaweicloud.com/7.0.0/openEuler24.03/x86_64/openGauss-All-7.0.0-openEuler24.03-x86_64.tar.gz
```

Verify the file before extraction:

```bash
echo '12a0242549b628a4feba242616cf945b682f3cacecf11d7d86a92107a31c8470  openGauss-All-7.0.0-openEuler24.03-x86_64.tar.gz' | sha256sum --check -
```

The package and checksum are from the [official openGauss download listing](https://opengauss.org/en/download/).

### 4. Extract the database and OM packages

```bash
tar -xzf openGauss-All-7.0.0-openEuler24.03-x86_64.tar.gz
find . -maxdepth 2 -type f \( -name '*.tar.bz2' -o -iname '*om*.tar.gz' \) -print
```

Extract the nested database and OM archives shown by `find` (the exact inner filenames may change by package build):

```bash
find . -maxdepth 2 -type f -name '*.tar.bz2' -exec tar -xjf '{}' -C . \;
find . -maxdepth 2 -type f -iname '*om*.tar.gz' -exec tar -xzf '{}' -C . \;
find . -type f -name gs_preinstall -o -name gs_install
```

### 5. Create cluster configuration

Set `NODE_NAME` to the stable short hostname and `NODE_IP` to the stable address chosen in step 1. Add the mapping to `/etc/hosts` if DNS does not resolve it. Create `/opt/hcie-opengauss/7.0.0/cluster_config.xml` using the one-node template below, replacing the two placeholders:

```xml
<?xml version="1.0" encoding="UTF-8"?>
<ROOT>
  <CLUSTER>
    <PARAM name="clusterName" value="hcieLab" />
    <PARAM name="nodeNames" value="NODE_NAME" />
    <PARAM name="gaussdbAppPath" value="/opt/huawei/install/app" />
    <PARAM name="gaussdbLogPath" value="/var/log/omm" />
    <PARAM name="gaussdbToolPath" value="/opt/huawei/install/om" />
    <PARAM name="corePath" value="/opt/huawei/install/corefile" />
    <PARAM name="clusterType" value="single-inst" />
    <PARAM name="backIp1s" value="NODE_IP" />
  </CLUSTER>
  <DEVICELIST>
    <DEVICE sn="NODE_NAME">
      <PARAM name="name" value="NODE_NAME" />
      <PARAM name="azName" value="AZ1" />
      <PARAM name="azPriority" value="1" />
      <PARAM name="backIp1" value="NODE_IP" />
      <PARAM name="sshIp1" value="NODE_IP" />
      <PARAM name="dataNum" value="1" />
      <PARAM name="dataPortBase" value="15400" />
      <PARAM name="dataNode1" value="/opt/huawei/install/data/dn" />
      <PARAM name="dataNode1_syncNum" value="0" />
    </DEVICE>
  </DEVICELIST>
</ROOT>
```

### 6. Run `gs_preinstall` and answer its prompts

Find the extracted OM script directory, then run the pre-install command as root. For example:

```bash
OM_SCRIPT_DIR=$(dirname "$(find /opt/hcie-opengauss/7.0.0 -type f -name gs_preinstall -print -quit)")
python3 "$OM_SCRIPT_DIR/gs_preinstall" -U omm -G dbgrp \
  -X /opt/hcie-opengauss/7.0.0/cluster_config.xml \
  --skip-os-set --skip-hostname-set
```

Read each prompt and respond in the terminal. The skip flags preserve the host OS tuning and hostname; review the generated pre-install output before continuing.

### 7. Run `gs_install` interactively as omm

```bash
GS_INSTALL=$(find /opt/hcie-opengauss/7.0.0 -type f -name gs_install -print -quit)
su - omm -c "$GS_INSTALL -X /opt/hcie-opengauss/7.0.0/cluster_config.xml"
```

Enter and confirm a strong database password when prompted. Keep it in your password manager; never commit it to this repository or put it directly in a shell command.

### 8. Check status and connect

```bash
su - omm
/opt/huawei/install/om/script/gs_om -t status --detail
gsql -d postgres -p 15400
```

Expected cluster state is `Normal` and the data node state is `Primary Normal`.

## Runtime note

The V7 package used for this procedure did not include `pageinspect`. Building that extension from source required server-generated headers not shipped in the binary package. The storage/page inspection lab therefore needs a separately built, version-matched extension or should use alternative catalog and SQL demonstrations. The remaining labs can use this instance.

## References

- [openGauss downloads](https://opengauss.org/en/download/)
- [openGauss deployment documentation](https://docs.opengauss.org/en/docs/latest/installation_guide/installation_overview.html)
