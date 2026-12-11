# Host tuning notes for the HCIE lab VM

The settings below were applied at runtime on one openEuler 24.03 VM to pass the selected V7 pre-install checks. They are **observations for that lab machine**, not universal production values. They were not persisted across reboot. Consult the matching openGauss deployment guide and your operating-system/storage owners before changing a host.

The lab VM had 8 vCPU, 30 GiB RAM, one `/dev/sda` virtual disk, and used TCP port 15400. Its runtime settings included:

| Setting | Lab value | Notes |
| --- | --- | --- |
| `net.ipv4.tcp_keepalive_time` | `30` | Runtime sysctl |
| `net.ipv4.tcp_keepalive_intvl` | `30` | Runtime sysctl |
| `kernel.sem` | `250 6400000 1000 25600` | Semaphore limits |
| `net.core.somaxconn` | `65535` | Connection backlog |
| `kernel.shmall` | `1152921504606846720` | Shared memory page limit reported by checker |
| `kernel.shmmax` | `18446744073709551615` | Shared memory byte limit reported by checker |
| `/sys/block/sda/queue/scheduler` | `mq-deadline` | Only applies if the device exposes this scheduler |
| transparent huge pages | `never` | Runtime setting |

The checker also reported file-limit and `vm.min_free_kbytes` warnings. These were not silently changed. `firewalld` remained active and SELinux remained enforcing. The VM CPU lacked `rdtscp` and AVX features; a host sysctl cannot add CPU capabilities.

For a reproducible run, record the previous values, apply only values validated for the target host, rerun `gs_checkos`, and document rollback. Do not copy these values into persistent sysctl or bootloader configuration without a separate review.

To apply the recorded profile on the matching lab VM, review the helper and run it as root:

```bash
less scripts/apply-hcie-lab-tuning.sh
sudo bash scripts/apply-hcie-lab-tuning.sh
```

It prompts for the exact phrase `APPLY LAB TUNING` and writes the previous values to a root-only snapshot under `/var/tmp`. If a setting fails, it attempts to restore all saved runtime values. The change is runtime-only and resets at reboot. For a disk other than `/dev/sda`, set `DATA_DEVICE` to its sysfs name after reviewing the device:

```bash
sudo DATA_DEVICE=nvme0n1 bash scripts/apply-hcie-lab-tuning.sh
```
