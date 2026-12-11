# Primary/standby deployment reference

The repository does not provide an automated primary/standby installer. The previous automation disabled host security controls, passed passwords through shell variables, and assumed password-based root SSH; it was removed rather than retained as a recommended workflow.

Use the vendor deployment documentation for the exact openGauss release and operating system. A multi-node deployment needs coordinated host preparation, stable DNS/IP mappings on every node, SSH trust, compatible packages, port/firewall planning, synchronized cluster XML, and a tested failover procedure. Those requirements are environment-specific and should not be hidden behind an unreviewed one-click script.

The file [primary-standby.xml.example](../examples/cluster/primary-standby.xml.example) is a field reference only. Replace every `REPLACE_...` value, validate XML and networking, then follow the documented `gs_preinstall`, `gs_install`, and cluster verification steps for the exact product version. Do not run the template as-is. Compare the result with the [openGauss 7.0.0 XML configuration reference](https://docs.opengauss.org/en/docs/7.0.0/installation_guide/creating_an_xml_configuration_file.html).

Before using a cluster for production, separately plan and test backup/restore, fencing and failover, monitoring, patching, TLS, credential rotation, firewall rules, storage capacity, and recovery-time objectives.
