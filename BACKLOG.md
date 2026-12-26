# Work tracking

Use [GitHub Issues](https://github.com/nathanmcnulty/azd-sysmon/issues) to track work.

## Existing issues

- **SYS-003** — Validate a clean install of the pinned AMA client MSI on a supported disposable Windows client. [#27](https://github.com/nathanmcnulty/azd-sysmon/issues/27)
- **SYS-004** — Exercise the real Defender Live Response publish/delete path. [#28](https://github.com/nathanmcnulty/azd-sysmon/issues/28)
- **SYS-005** — Test an Intune AMA content update and rollback using a later pinned MSI. [#28](https://github.com/nathanmcnulty/azd-sysmon/issues/28)
- **SYS-006** — Run a controlled client AMA tenant-scope canary with explicit approval. [#29](https://github.com/nathanmcnulty/azd-sysmon/issues/29)
- **SYS-007** — Exercise `AZD_SYSMON_PRESERVE_EXTERNAL_RESOURCES` and adopted-object behavior against disposable tenant objects. [#29](https://github.com/nathanmcnulty/azd-sysmon/issues/29)
- **SYS-008** — Rehearse a partial-failure recovery. [#29](https://github.com/nathanmcnulty/azd-sysmon/issues/29)

## Follow-ups to triage

- **SYS-009** — Measure canary traffic by event ID, assess privacy and cost, and decide whether to narrow the Sysmon XPath per supported configuration.
- **SYS-010** — Add a manual Windows integration workflow with explicit disposable Azure, Graph, Intune and Sentinel targets, mutation off by default, and redacted output.
- **SYS-011** — Evaluate scheduled read-only smoke checks for Graph Intune, Azure Monitor monitored objects, and Defender library API drift.
- **SYS-015** — Keep action pins, Dependabot, security checks and vendored component locks synchronized after releases.
- **SYS-018** — Document repository ownership and confirm the validation, CodeQL and dependency review settings.
- **SYS-019** — Reconcile the Reference consumer registry when component pins or canonical repository metadata change.
- **SYS-020** — For new Sysmon Modular or AMA releases, update pinned inputs and generated artifacts together, verify two offline builds, and track live compatibility separately.
- **SYS-021** — Refresh operational and validation documentation when live tests change known limits or endpoint behavior.
