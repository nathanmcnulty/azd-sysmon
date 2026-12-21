# Configuration

The template uses AZD environment values so the safe default is an empty optional setting rather than an implicit tenant mutation.

## Core settings

| Setting | Default | Effect |
| --- | --- | --- |
| `AZD_SYSMON_CONFIG` | `balanced` | Packaged configuration used by the Intune path and defaulted by the VM/Live Response paths. The standard choices are `balanced`, `filedelete`, `excludes-only`, and `mde-augmented`; a custom build uses the XML filename stems instead. |
| `AZD_SYSMON_DCR_NAME` | `dcr-sysmon-<environment>` | Name of the optional DCR in the AZD resource group. |
| `AZD_SYSMON_LOG_ANALYTICS_WORKSPACE_RESOURCE_ID` | empty | Existing workspace resource ID. Empty means no DCR or Sentinel integration is provisioned. |
| `AZD_SYSMON_PROMPT_FOR_OPTIONAL_SETTINGS` | empty/false | If true, the pre-provision hook asks for a workspace ID when one is not already set. Pressing Enter keeps the integration disabled. |
| `AZD_SYSMON_AZURE_VM_RESOURCE_IDS` | empty | Comma-, semicolon-, or newline-separated full Azure VM resource IDs. Empty means no VM installation or DCR association. |

## Explicit feature gates

| Setting | Required companion | Effect |
| --- | --- | --- |
| `AZD_SYSMON_DEPLOY_INTUNE=true` | `AZD_SYSMON_INTUNE_GROUP_ID=<GUID>` and `AZD_SYSMON_GRAPH_ACCOUNT=<administrator UPN>` | Creates/updates the owned Graph beta Remediation and assigns it to exactly the specified group. |
| `AZD_SYSMON_DEPLOY_AMA_APPLICATION=true` | Prepared MSI from `Build-AmaPackage.ps1`, group GUID and Graph account above | Publishes the pinned AMA client MSI as a required Intune application for that group. |
| `AZD_SYSMON_PUBLISH_LIVE_RESPONSE_LIBRARY=true` | MDE `Library.Manage` and `AZD_SYSMON_MDE_ACCOUNT=<administrator UPN>` | Uploads the generated Live Response script to the tenant library. It does not run it. |
| `AZD_SYSMON_CLIENT_AMA_TENANT_SCOPE=true` | workspace ID plus `AZD_SYSMON_CONFIRM_TENANT_SCOPE=I_UNDERSTAND_TENANT_WIDE_SCOPE` | Creates/updates the named tenant monitored-object association. This is tenant-wide for client-installed AMA and is intentionally fail-closed. |
| `AZD_SYSMON_REMOVE_CLIENT_AMA_ASSOCIATION=true` | confirmation string above | During `azd down`, removes only the recorded client AMA association. The monitored object is retained. |
| `AZD_SYSMON_ACKNOWLEDGE_DANGLING_CLIENT_AMA_ASSOCIATION=<recorded association name>` | Inspect the selected environment's `azd-sysmon-state.json` receipt and accept the dangling reference | Allows `azd down` to delete the AZD-owned DCR while retaining the named tenant-wide client AMA association. The association must be removed separately. An exact, case-sensitive name match is required. |
| `AZD_SYSMON_PRESERVE_EXTERNAL_RESOURCES=true` | exact dangling-association acknowledgment above if a client AMA association may exist | During `azd down`, retains receipt-bound Intune, Defender, and client AMA objects for manual cleanup. The VM association to the AZD-owned DCR is still removed before the AZD resource group is deleted. |
| `AZD_SYSMON_REMOVE_ADOPTED_EXTERNAL_RESOURCES=true` | none | Allows `azd down` to remove Intune or Defender objects that were explicitly adopted with `-AdoptExisting`. Without this setting, adopted objects are retained. |

## Minimal configuration for MDE hosts

Use the **MDE augment** profile as the starting point for endpoints already onboarded to Microsoft Defender for Endpoint. Leave the packaged `balanced` default for other endpoints, or choose `filedelete`, `excludes-only`, or a reviewed custom configuration for their requirements. Existing Intune, Live Response and Azure VM packages still contain their original XML, including the earlier `mde-augmented` option. Selecting it there does not select the current recipe.

The [pinned upstream recipe](https://github.com/olafhartong/sysmon-modular/blob/a45dedb13a43c0d8ea1fc6b580a0ac396fa74457/0_custom_configuration/README.md#mde-augment-configuration) merges modules except those in the reviewed MDE exclusion list, and drops rules unsupported by its Sysmon 15.21 target. New modules are not automatically classified as covered by MDE. Both pinned XML variants use schema 4.91. Profile selection does not onboard or license MDE, and does not configure AMA or an event destination.

On a supported Windows host, confirm there is no standalone Sysmon and enable the inbox Sysmon optional feature using the [Microsoft procedure](https://learn.microsoft.com/en-us/windows/security/operating-system-security/sysmon/how-to-enable-sysmon). Save the previously approved configuration XML before applying the new profile. Use 64-bit PowerShell 7.6 or newer as an administrator. The configuration-only command verifies the pins, uses the Microsoft-signed inbox binary, and selects install or update based on the existing service.

```powershell
pwsh -File .\scripts\Set-MdeAugmentConfiguration.ps1 -VerifyOnly
pwsh -File .\scripts\Set-MdeAugmentConfiguration.ps1 -Confirm
```

Check the running Sysmon service, the applied configuration with the inbox tool's `-c` readback, and a fresh event in `Microsoft-Windows-Sysmon/Operational`. Review coverage and event volume.

The launcher checks the active filename and hash using the signed inbox executable before verifying that the Operational channel is enabled. If channel verification fails after a confirmed apply, reconcile the active configuration and channel before repeating the apply. The Server 2025 Datacenter Azure Edition pilot at build `26100.33922` confirmed the exact no-archive config and running service. Both PowerShell and native event queries failed to read the documented channel, so the pilot could not verify a fresh Sysmon event. [Sysmon setup and Operational log](https://learn.microsoft.com/en-us/windows/security/operating-system-security/sysmon/how-to-enable-sysmon)

When enabling an optional feature, check its DISM result for a restart requirement. `-NoRestart` suppresses a reboot and prompt. Configuration changes to an installed Sysmon service are documented as dynamic. KB5143588 describes the hotpatch itself as reboot-free and does not establish a restart requirement for Sysmon feature setup. [DISM optional feature guidance](https://learn.microsoft.com/en-us/powershell/module/dism/enable-windowsoptionalfeature?view=windowsserver2025-ps#-norestart) · [KB5143588](https://support.microsoft.com/en-us/servicing/os/hotpatch/windows-server-2025/2026/kb5143588-windows-server-2025-security-update)

Restore a previous deployment by passing the saved, approved XML to the inbox tool with `-c`. On a disposable host that started without Sysmon, restore the original service and optional-feature state using the Microsoft procedure.

### Deleted-file retention

The default clears the upstream archive-directory setting and explicitly disables Event ID 23 with an empty `FileDelete` include filter. It keeps upstream's existing `FileDeleteDetected` (Event ID 26) filters, which log matching deletions without retaining their contents. Use one configuration owner per endpoint so a later deployment does not replace the selected XML.

The verbatim upstream XML sets `ArchiveDirectory=Sysmon` and has a `FileDelete` exclusion rule. Deletions outside its exclusions can leave copies in the protected `Sysmon` directory at the volume root, such as `C:\Sysmon`. The XML has no retention period or size cap. For scale, retaining 1,000 files of 1 MiB per day would consume about 0.98 GiB per day or 29.3 GiB over 30 days before filesystem overhead or deduplication. Actual growth depends on matched deletions and retained bytes. Switching to the default prevents future matching copies but does not reclaim files already in the archive. [Microsoft Sysmon event and archive documentation](https://learn.microsoft.com/en-us/sysinternals/downloads/sysmon#event-id-23-filedelete-file-delete-archived)

For a pilot that explicitly authorizes retention and has a disk budget and disposal owner, verify and select the exact upstream XML with `-AllowDeletedFileArchiving`:

```powershell
pwsh -File .\scripts\Set-MdeAugmentConfiguration.ps1 -VerifyOnly -AllowDeletedFileArchiving
pwsh -File .\scripts\Set-MdeAugmentConfiguration.ps1 -Confirm -AllowDeletedFileArchiving
```

Compare an exact benign deletion on each profile using the fresh Event ID 16 configuration evidence and the test file's Event ID 23 `Archived` value, if emitted. Keep the test to a disposable host and one small file per profile. Review any archive data through approved access. Record the initial and final free space and the exact retained item size if available.

To reproduce the committed XML, use a fresh upstream checkout at the commit in [profile.json](../config/mde-augment/profile.json). Verify the listed release merger SHA-256 and place it on PATH, then invoke upstream's documented `0_custom_configuration/generate-sysmonconfig-mde-augment.sh <output-path>`. That helper validates the output. Compare the result byte for byte against `sysmonconfig-mde-augment.xml` and its upstream SHA-256. The separate default changes only `ArchiveDirectory` and the `FileDelete` rule. Its SHA-256 and the exact comparison are maintained independently. Run from a checkout without competing local merger binaries.

## Selecting another Intune default

The embedded Intune detection and remediation scripts must agree on the selected default. Rebuild them and review the generated diff before changing the environment value:

```powershell
pwsh -File .\scripts\Build-SysmonPackages.ps1 -DefaultConfiguration filedelete
azd env set AZD_SYSMON_CONFIG filedelete
```

Live Response and Azure VM scripts accept the configuration as a script argument even when the generated default remains `balanced`.

The packaged legacy MDE option remains pinned in `config/sysmon-modular-release.json`. The configuration-only path above uses its own recipe and XML pin.

## Replacing the packaged configurations

The builder accepts a custom folder containing one or more complete Sysmon XML configurations:

```powershell
pwsh -File .\scripts\Build-SysmonPackages.ps1 `
    -CustomConfigurationFolder .\config\custom `
    -DefaultConfiguration workstation

azd env set AZD_SYSMON_CONFIG workstation
azd up
```

The folder is a replacement source, not an overlay: when it is supplied, Olaf’s configurations are not downloaded or included. Each top-level `.xml` file becomes a choice based on its filename stem, such as `workstation.xml` → `workstation`; keys are normalized to lowercase and must contain only letters, numbers, and hyphens. The builder validates the Sysmon XML shape, records SHA-256 hashes in `config/generated-package-manifest.json`, and rejects generated Intune scripts at or above 200 KB.

External deployment targets require an explicit `AZURE_SUBSCRIPTION_ID`. The pre-provision hook verifies its AzureCloud tenant and records `AZURE_TENANT_ID`. Workspace and VM targets must belong to that subscription. Intune assignments run daily at 09:00 device-local time. Existing assignments to other targets or filtered assignments block updates until reviewed in Intune.
