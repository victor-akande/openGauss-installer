# WSL2 lab installation: openGauss 7.0.0 on openEuler 24.03

This guide covers a single-node openGauss 7.0.0 Enterprise lab/evaluation deployment inside openEuler 24.03 x86_64 on WSL2. It reflects one reported WSL2 installation, not general compatibility, vendor support, production readiness, or a recommendation to run a database in WSL2. Use a disposable instance and retain backups outside the WSL virtual disk.

For the standard native-VM procedure, see the [openEuler V7 installation guide](single-node-openeuler-24.03-v7.md).

## Prerequisites

- An openEuler 24.03 x86_64 WSL2 distribution with root access, working `dnf`, and internet access.
- WSL systemd support enabled. Merge the following into `/etc/wsl.conf` without removing other settings:

  ```ini
  [boot]
  systemd=true
  ```

  Run `wsl --shutdown` from Windows, then launch the distribution again. The installer leaves service startup under operator control.
- An interactive terminal, a hostname that matches `hostname -s`, and an IPv4 address currently assigned to the WSL instance.
- Enough memory and free space for the database and workload. WSL resources and the WSL virtual disk are managed by Windows and may not behave like a dedicated VM.

WSL networking may assign a different IPv4 address after a restart. Reserve or otherwise stabilize the address if your WSL setup allows it; otherwise use the installed [`repair-dhcp-ip.sh`](../scripts/repair-dhcp-ip.sh) helper after the address changes. The helper repairs a running single-node cluster; it cannot recover an address that is no longer assigned to the instance.

## SSH and cron services

The installer installs the vendor runtime packages, including OpenSSH server, Java 8, `numactl`, `unixODBC`, `cronie`, and `libaio`. It does not generate SSH host keys or start/enable services. Before resuming at vendor pre-installation, review and run the applicable commands explicitly:

```bash
ssh-keygen -A
/usr/sbin/sshd -t
systemctl enable --now sshd
systemctl enable --now crond
systemctl is-active sshd
systemctl is-active crond
```

Starting `sshd` opens a listener on port 22. Review WSL networking and Windows firewall exposure before enabling it. The installer checks that `sshd` configuration is valid and both `sshd` and `crond` are active before invoking `gs_preinstall`; it stops with guidance rather than making these service changes itself.

## Install

From a clone of the `V7-wsl2` branch, inspect and run the installer as root:

```bash
git clone --branch V7-wsl2 https://github.com/victor-akande/openGauss-installer.git
cd openGauss-installer
less scripts/install-single-node.sh
sudo bash scripts/install-single-node.sh
```

The script uses the official package under the OBS `openEuler24.03/x86/` path while retaining the archive's `x86_64` filename, verifies the pinned SHA-256, and preserves the vendor prompts. It does not disable SELinux/firewalld, change hostnames, reboot, or apply kernel tuning. Review the plan before confirming and choose a strong database password only at the vendor prompt.

## Check WSL2 kernel settings

Run the vendor checker after extraction and before pre-installation:

```bash
/opt/hcie-opengauss/7.0.0/script/gs_checkos \
  -i A -h "$(hostname -s)" \
  -X /opt/hcie-opengauss/7.0.0/cluster_config.xml \
  --skip-item-num=A11 --detail
```

The reported WSL2 run required runtime adjustments for several `gs_checkos` abnormalities: TCP keepalive, semaphore limits, connection backlog, shared-memory limits, I/O scheduler, and transparent huge pages. The following are the values that run applied, not universal WSL or production settings:

```bash
sudo sysctl -w net.ipv4.tcp_keepalive_time=30
sudo sysctl -w net.ipv4.tcp_keepalive_intvl=30
sudo sysctl -w 'kernel.sem=250 6400000 1000 25600'
sudo sysctl -w net.core.somaxconn=65535
sudo sysctl -w kernel.shmall=1152921504606846720
sudo sysctl -w kernel.shmmax=18446744073709551615
```

Only apply settings that the checker reports and that you have reviewed for this WSL instance. The observed `vm.min_free_kbytes` and file-limit warnings remained warnings after tuning. On the reported host, the I/O scheduler was changed to `mq-deadline` only on devices that exposed it, and transparent huge pages were set to `never`; device names and kernel interfaces vary. Check current values first, re-run `gs_checkos`, and expect runtime changes to be reset by a WSL/kernel restart. Do not copy these values into persistent configuration without separate review. The general HCIE tuning helper targets a different lab VM and is not automatically suitable for WSL2.

If pre-installation fails after a host issue is corrected, continue using the checkpoint instructions below. Do not alter host settings merely to silence a warning; the vendor checker distinguishes warnings from abnormal results.

## Resume safely after an error

The installer records its stage status atomically in the root-owned file `/opt/hcie-opengauss/7.0.0/.installer-state`. After correcting a recoverable issue, run:

```bash
sudo bash scripts/install-single-node.sh --resume
```

It verifies completed-stage outputs and skips stages that still validate. It can repeat safe preparation stages such as dependency checks, download/extraction, configuration, and readiness checks. It does not discard the partial download or existing database files to restart.

If the failure or interruption happened inside `gs_preinstall` or `gs_install`, inspect the vendor output and `/var/log/omm` first. Those commands can leave partial system or database state, so they are not retried implicitly. If you have determined a retry is safe, request only that stage:

```bash
sudo bash scripts/install-single-node.sh --resume --retry-stage preinstall
sudo bash scripts/install-single-node.sh --resume --retry-stage install
```

Do not remove the checkpoint or `/opt/huawei/install` to force a clean run. If a checkpoint is missing, corrupt, or refers to another host/IP, stop and inspect or recover the existing installation rather than starting over on top of it. The database password is never saved; the vendor may prompt again when an explicitly retried install stage runs.

## Verify

After installation, check the cluster and connect as `omm`:

```bash
sudo su - omm -c 'gs_om -t status --detail'
sudo su - omm -c 'gsql -d postgres -p 15400'
```

The reported WSL2 run reached `cluster_state: Normal` with a `Primary Normal` data node after installing the missing OS packages, preparing SSH/cron, applying selected runtime settings, and completing `gs_preinstall` and `gs_install`. That single result does not guarantee other WSL2 builds, resource configurations, or Windows networking setups will work.
