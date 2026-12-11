# Security and operations

## Before installation

- Use a dedicated lab VM or an approved maintenance window.
- Confirm the hostname and IP are stable and resolve consistently on every node.
- Keep SELinux enforcing and firewalld active unless an approved deployment design requires a reviewed policy change.
- Restrict SSH to approved administrators and use key-based access where possible.
- Review package origin and checksum before extraction.
- Keep database credentials out of scripts, configuration files, command arguments, and version control.

## After installation

- Restrict database network access to required clients and cluster members.
- Record the installed version, package checksum, node configuration, and host tuning.
- Set up and test physical/logical backups and point-in-time recovery before storing important data.
- Monitor disk space, WAL growth, logs, memory, and cluster status.
- Test restore and failover procedures on a disposable environment.
- Apply vendor updates using a separately reviewed upgrade plan.

## Data safety

Installation is not backup. Do not use destructive lab exercises against valuable data. Keep generated cluster XML, credential material, backup archives, and database data outside the Git repository.
