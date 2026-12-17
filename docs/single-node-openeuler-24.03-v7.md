# Single-node installation: openGauss 7.0.0 on openEuler 24.03

This guide and installer target **openEuler 24.03 x86_64** with the openGauss **7.0.0 Enterprise** package. The native-VM procedure was exercised on openEuler 24.03 LTS SP3. The separate [WSL2 guide](wsl2-openeuler-24.03-v7.md) describes a reported lab/evaluation installation, with additional WSL-specific limitations. These workflows are intended for disposable training or evaluation hosts. They are not a vendor-supported installation product or a production certification.

The HCIE training material includes V5 procedures. This host uses V7 because a matching V5 package was not available for the installed OS. Commands, features, and behavior can differ between versions; follow the exam material when answering version-specific questions.

## Prerequisites

- A clean openEuler 24.03 x86_64 VM with root access, working `dnf`, and internet access. For WSL2, follow the additional [WSL2 prerequisites](wsl2-openeuler-24.03-v7.md#prerequisites).
- Adequate RAM and free disk space under `/opt`; the tested lab VM had 8 vCPU, 30 GiB RAM, and a 50 GB disk. Allow additional space for lab datasets, WAL, backups, and core files.
- A stable hostname and IPv4 address assigned to the host. Use a DHCP reservation where possible.
- An interactive terminal. `gs_preinstall` and `gs_install` prompt during setup.
- Review of the official [openGauss installation documentation](https://docs.opengauss.org/en/docs/latest/installation_guide/installation_overview.html) and local host security policy.

Do not run this on a host that already has an openGauss installation under `/opt/huawei/install`. The script stops if that path exists. Back up any important data before changing a database host.

## What the installer changes

The installer downloads the official V7 package, verifies its pinned SHA-256, installs required operating-system packages, extracts the database and management packages under `/opt/hcie-opengauss/7.0.0`, installs the DHCP recovery helper at `/opt/hcie-opengauss/7.0.0/repair-dhcp-ip.sh`, appends a node mapping to `/etc/hosts` only when it is missing, and runs the vendor pre-install and install programs. It saves an atomic, root-owned stage checkpoint at `/opt/hcie-opengauss/7.0.0/.installer-state` so safe, completed stages can be verified and skipped after a failure.

It does not disable SELinux or firewalld, change `sshd_config` or the hostname, alter swap, reboot the host, automate vendor prompts, or save the database password. The vendor pre-install tool may establish temporary root SSH trust during its interactive setup; the installer passes `--delete-root-trust` to request cleanup afterward. Package installation and database deployment require root and `omm` permissions respectively.

## Install

Clone the repository, review the script, and run it in an interactive terminal:

```bash
git clone --branch V7-wsl2 https://github.com/victor-akande/openGauss-installer.git
cd openGauss-installer
less scripts/install-single-node.sh
sudo bash scripts/install-single-node.sh
```

Enter the node's current hostname and an IPv4 address assigned to a local interface. Review the displayed plan and confirm. The script checks the operating system, architecture, required paths, and package checksum before installation. Read each `gs_preinstall` prompt and respond deliberately.

If a stage fails, fix the reported issue and resume without repeating verified completed stages:

```bash
sudo bash scripts/install-single-node.sh --resume
```

The saved hostname and address must still match the running host. A failed or interrupted `gs_preinstall` or `gs_install` may have left partial state; inspect vendor output and logs before deliberately retrying only that stage:

```bash
sudo bash scripts/install-single-node.sh --resume --retry-stage preinstall
sudo bash scripts/install-single-node.sh --resume --retry-stage install
```

Do not delete the checkpoint, package directory, or `/opt/huawei/install` to force a retry. If the checkpoint is missing or inconsistent, inspect the existing database installation and recover it using the vendor tools.

On the matching HCIE lab VM, run the optional [lab tuning helper](host-tuning.md) before installation if the pre-install checks require those same runtime values. Review the host check output on other systems and apply only approved settings.

When `gs_install` prompts for a database password, enter a strong, unique password. On the V7 setup tested for this guide, passwords longer than 15 characters were rejected; select a strong value within the accepted range shown by the installer. Store it in an approved password manager. Do not place it in shell history or a command-line argument.

## Optional host tuning

Installation does not require a general-purpose initialization script. Run the vendor `gs_checkos` checks and assess each reported item against the host's role and policy. For reproducing the HCIE VM only, [host tuning notes](host-tuning.md) record the observed settings and `scripts/apply-hcie-lab-tuning.sh` can apply them at runtime after an explicit confirmation. Those settings are not universally appropriate and are not applied by the installer.

## Recover after DHCP changes the IP address

The recovery helper is installed at `/opt/hcie-opengauss/7.0.0/repair-dhcp-ip.sh`. It chooses the IPv4 source address on the default-route NIC automatically. It updates `/etc/hosts`, the cluster XML, `postgresql.conf`, and `pg_hba.conf`; then it regenerates and distributes the static configuration with `gs_om`, starts the cluster, and confirms it is `Normal`. The static configuration is regenerated using the [V7 `gs_om` tool](https://docs.opengauss.org/en/docs/7.0.0/tool_and_commandreference/gs_om.html).

Run the dry-run first, from the VM console or an SSH session to the VM's current address:

```bash
sudo bash /opt/hcie-opengauss/7.0.0/repair-dhcp-ip.sh --dry-run
```

Check the reported NIC and new IP. If the database NIC is not the default-route NIC, specify it explicitly:

```bash
sudo bash /opt/hcie-opengauss/7.0.0/repair-dhcp-ip.sh --interface enp1s0 --dry-run
```

When the detected address is correct, run the repair and type `REPAIR` at its confirmation prompt:

```bash
sudo bash /opt/hcie-opengauss/7.0.0/repair-dhcp-ip.sh
```

The script saves protected copies of the four edited files in a unique directory under `/var/backups`, stops the local database cleanly if it is running, updates the address, regenerates static configuration, and restarts the cluster. If it fails after stopping the database, it prints the backup path and does not roll configuration back automatically. Inspect the error and logs, correct the issue, then rerun; the file updates are safe to repeat. It does not restore an address that DHCP has already released. If the configured and active address already match and the cluster is healthy, it exits without restarting the database.

For an existing installation created before this helper was added, download the current `V7` branch and install the helper once:

```bash
sudo git clone --branch V7 https://github.com/victor-akande/openGauss-installer.git /opt/hcie-opengauss-installer
sudo install -m 0750 /opt/hcie-opengauss-installer/scripts/repair-dhcp-ip.sh /opt/hcie-opengauss/v7.0.0/repair-dhcp-ip.sh
```

Reserve the DHCP address if possible; the helper is for recovering from a change, not a substitute for stable addressing.

## Verify and connect

After `gs_install` completes, the script checks the cluster status. You can check it again and connect as `omm`:

```bash
sudo su - omm
gs_om -t status --detail
gsql -d postgres -p 15400
```

Expected state for this single-node cluster is `Normal`, with the data node shown as `Primary Normal`. Check vendor logs under `/var/log/omm` if installation or startup fails.

## Lab-specific limitations

- The installed VM reports missing `rdtscp`/AVX CPU features; these can affect performance demonstrations and benchmark comparisons.
- The V7 binary package does not ship `pageinspect`. An extension build from source required server-generated headers absent from the binary package. For page-level exercises, use a compatible prebuilt extension or demonstrate related concepts through catalogs and SQL; do not install a mismatched extension binary.
- Allow enough free disk for imported datasets, WAL, backups, and core files. The original VM had a 50 GB disk and limited remaining space after installation.

## Manual installation

Run these commands as root, except where the step says to use `omm`. Keep the vendor tools interactive and answer their prompts yourself.

### 1. Check the target host

```bash
cat /etc/os-release
uname -m
hostname -s
ip -4 address
df -h /opt
```

Confirm openEuler 24.03 x86_64, choose an IPv4 address assigned to the host, and make sure the hostname/address mapping is consistent. Reserve the DHCP address if applicable.

### 2. Install dependencies and fetch the package

```bash
dnf install -y curl tar bzip2 openblas numactl unixODBC \
  java-1.8.0-openjdk-headless cronie libaio openssh-server
mkdir -p /opt/hcie-opengauss/7.0.0
cd /opt/hcie-opengauss/7.0.0
curl --fail --location --retry 3 --output openGauss-All-7.0.0-openEuler24.03-x86_64.tar.gz \
  https://opengauss.obs.cn-south-1.myhuaweicloud.com/7.0.0/openEuler24.03/x86/openGauss-All-7.0.0-openEuler24.03-x86_64.tar.gz
printf '%s  %s\n' \
  '12a0242549b628a4feba242616cf945b682f3cacecf11d7d86a92107a31c8470' \
  openGauss-All-7.0.0-openEuler24.03-x86_64.tar.gz | sha256sum --check -
```

The pinned package checksum was verified for this V7 archive. The package is listed on the [official openGauss download page](https://opengauss.org/en/download/).

### 3. Extract the package layers

```bash
tar -xzf openGauss-All-7.0.0-openEuler24.03-x86_64.tar.gz
tar -xjf openGauss-Server-7.0.0-openEuler24.03-x86_64.tar.bz2
tar -xzf openGauss-OM-7.0.0-openEuler24.03-x86_64.tar.gz
```

If the all-in-one archive includes the Cluster Manager package and your deployment requires it, extract its matching `openGauss-CM-7.0.0-openEuler24.03-x86_64.tar.gz` archive as well. Confirm the `script/gs_preinstall` and `script/gs_install` files exist before continuing.

Before running `gs_preinstall`, make sure `sshd` has valid host keys and is active, `crond` is active, and `/usr/bin/crontab` exists. The installer checks these conditions but does not generate keys or start/enable services. Run the supplied host diagnostic and review its results before pre-installation:

```bash
/opt/hcie-opengauss/7.0.0/script/gs_checkos -i A
```

Use the lab tuning helper only for the matching lab VM. For any other host, follow the openGauss guidance and your local change policy.

### 4. Create the cluster XML and host mapping

Copy [the single-node XML example](../examples/cluster/single-node.xml.example) to `/opt/hcie-opengauss/7.0.0/cluster_config.xml`. Replace each `REPLACE_...` value with the chosen cluster name, current short hostname, and host IPv4 address. The hostname must resolve to that address; add an `/etc/hosts` mapping only if DNS does not already provide it. Do not leave placeholders in the XML.

### 5. Prepare the host with `gs_preinstall`

```bash
python3 /opt/hcie-opengauss/7.0.0/script/gs_preinstall \
  -U omm -G dbgrp \
  -X /opt/hcie-opengauss/7.0.0/cluster_config.xml \
  --skip-os-set --skip-hostname-set --delete-root-trust
```

This runs as root. Read and answer each prompt. The skip options leave OS tuning and hostname configuration under your control; the host mapping must already be correct. The `--delete-root-trust` option asks the vendor tool to remove root SSH trust after pre-installation.

### 6. Install the database and verify it

```bash
su - omm -c '/opt/hcie-opengauss/7.0.0/script/gs_install -X /opt/hcie-opengauss/7.0.0/cluster_config.xml'
su - omm -c '/opt/huawei/install/om/script/gs_om -t status --detail'
su - omm -c 'gsql -d postgres -p 15400'
```

Enter the database password only at the vendor prompt. Confirm the cluster is `Normal` and the node is `Primary Normal`. If installation stops or reports a warning, inspect its message and `/var/log/omm` before repeating any step. Never remove an existing database directory to retry installation.
