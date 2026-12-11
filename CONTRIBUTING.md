# Contributing

## Before submitting changes

- Keep the supported OS, architecture, openGauss version, and limitations explicit.
- Never add credentials, private keys, real host addresses, database data, or vendor archives.
- Keep installation prompts visible. Do not pipe blanket answers into vendor tools.
- Avoid changing host security settings implicitly. Document any opt-in host tuning and its effect.
- Update the relevant guide and example whenever a script or supported configuration changes.

## Review checklist

- Confirm script paths and options against the exact openGauss package version being documented.
- Review destructive operations and existing-path behavior.
- Check shell syntax with `bash -n scripts/*.sh` and review whitespace with `git diff --check`.
- Test only in a disposable VM matching the documented OS and architecture before describing a workflow as verified.

## Scope

Changes that add support for another openGauss version, operating system, architecture, or topology should include package integrity data, prerequisites, a matching guide, and a validation record. Do not describe an untested path as production-ready.
