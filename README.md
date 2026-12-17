# openGauss deployment helpers

Small, reviewable installation helpers for openGauss lab and evaluation environments.

## Supported automated installation

The maintained installer supports a **single-node openGauss 7.0.0 Enterprise installation on openEuler 24.03 x86_64**. The native-VM workflow was exercised on openEuler 24.03 LTS SP3. The `V7-wsl2` branch documents a separate WSL2 lab/evaluation path; it is not a production certification. Other operating systems, architectures, versions, and high-availability topologies are not covered by the automated installer.

Start with the [installation guide](docs/single-node-openeuler-24.03-v7.md). It explains prerequisites, the interactive install, validation, DHCP recovery, resumable stages, and known limitations. For WSL2-specific systemd, SSH, and runtime-tuning requirements, see the [WSL2 guide](docs/wsl2-openeuler-24.03-v7.md). The installer is [`scripts/install-single-node.sh`](scripts/install-single-node.sh); it verifies the official package checksum and leaves vendor prompts visible. The [`repair-dhcp-ip.sh`](scripts/repair-dhcp-ip.sh) helper detects the active NIC address and repairs a single-node cluster after DHCP changes it.

## Repository layout

```text
docs/       Installation, operations, host-tuning, and security guidance
examples/   XML templates for single-node and primary/standby clusters
scripts/    Supported installer and explicit lab-tuning helper
```

## Scope and limitations

- This is a deployment aid, not a vendor-supported installer or a certification of production readiness.
- Use the official deployment documentation and your organization's change process for production systems.
- The primary/standby XML is a reference template. Multi-node deployment is documented as a manual workflow; there is no automated multi-node installer.
- The V7 binary package used here does not include `pageinspect`; see the installation guide for the storage-lab limitation.
- Never commit passwords, private keys, generated cluster XML, database data, or downloaded distribution archives.

## Security

The maintained scripts do not disable SELinux or firewalld, change `sshd_config`, change hostnames, reboot hosts, or place database passwords in files or process arguments. The vendor pre-install tool can establish temporary root SSH trust; the installer requests its cleanup after pre-installation. Review every command and host-specific setting before running it as root.

See [security and operations](docs/security-and-operations.md) and [contributing](CONTRIBUTING.md).

## License

No license is currently declared. Do not assume the repository grants permission to redistribute or reuse its contents; add an explicit license before accepting external contributions or publishing a release.
