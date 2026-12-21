#Requires -Version 7.6
[CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'Medium')]
param(
    [switch]$VerifyOnly,
    [switch]$AllowDeletedFileArchiving
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$profileDirectory = Join-Path (Split-Path $PSScriptRoot -Parent) 'config/mde-augment'
$configurationPin = Get-Content -LiteralPath (Join-Path $profileDirectory 'profile.json') -Raw | ConvertFrom-Json
if ($AllowDeletedFileArchiving) {
    $selected = $configurationPin.profiles.upstream
    $expectedFile = 'sysmonconfig-mde-augment.xml'
} else {
    $selected = $configurationPin.profiles.noArchive
    $expectedFile = 'sysmonconfig-mde-augment-no-archive.xml'
}
if ($configurationPin.configuration -cne 'mde-augment' -or
    $selected.fileName -cne $expectedFile -or
    $selected.sha256 -cnotmatch '^[a-f0-9]{64}$' -or
    $configurationPin.schemaVersion -cnotmatch '^\d+\.\d+$') {
    throw 'The MDE augment profile pin is invalid.'
}

$configurationPath = Join-Path $profileDirectory $selected.fileName
$stream = [IO.File]::Open($configurationPath, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::Read)
try {
    $hash = (Get-FileHash -InputStream $stream -Algorithm SHA256).Hash.ToLowerInvariant()
    if ($hash -cne $selected.sha256) { throw 'MDE augment configuration hash does not match the pinned profile.' }
    $stream.Position = 0
    $settings = [Xml.XmlReaderSettings]::new()
    $settings.DtdProcessing = [Xml.DtdProcessing]::Prohibit
    $settings.XmlResolver = $null
    $reader = [Xml.XmlReader]::Create($stream, $settings)
    try {
        $document = [Xml.XmlDocument]::new()
        $document.Load($reader)
    } finally {
        $reader.Dispose()
    }
    if ($document.DocumentElement.Name -cne 'Sysmon' -or
        $document.DocumentElement.GetAttribute('schemaversion') -cne $configurationPin.schemaVersion -or
        $null -eq $document.SelectSingleNode('/Sysmon/EventFiltering/RuleGroup')) {
        throw 'MDE augment configuration does not match the pinned Sysmon XML schema.'
    }

    if (-not $AllowDeletedFileArchiving) {
        $fileDeleteFilters = $document.SelectNodes('/Sysmon/EventFiltering//FileDelete')
        $archiveOptions = $document.SelectNodes('/Sysmon/ArchiveDirectory | /Sysmon/*[starts-with(local-name(), "CopyOnDelete")]')
        if ($archiveOptions.Count -ne 0 -or $fileDeleteFilters.Count -ne 1 -or
            $fileDeleteFilters[0].GetAttribute('onmatch') -cne 'include' -or $fileDeleteFilters[0].HasChildNodes) {
            throw 'The default MDE augment profile must explicitly disable deleted-file archiving.'
        }
    }

    $result = [ordered]@{
        configuration = $configurationPin.configuration
        deletedFileArchiving = [bool]$AllowDeletedFileArchiving
        sha256 = $hash
        schemaVersion = $configurationPin.schemaVersion
        upstreamCommit = $configurationPin.upstream.commit
    }
    if ($VerifyOnly) { return [pscustomobject]$result }

    if (-not $IsWindows -or -not [Environment]::Is64BitProcess) {
        throw 'Applying this profile requires 64-bit PowerShell on a supported Windows host.'
    }
    $action = if ($AllowDeletedFileArchiving) {
        'Apply the verbatim MDE augment profile with deleted-file archiving to inbox Sysmon'
    } else {
        'Apply the MDE augment profile without deleted-file archiving to inbox Sysmon'
    }
    if (-not $PSCmdlet.ShouldProcess([Environment]::MachineName, $action)) { return }

    $feature = Get-WindowsOptionalFeature -Online -FeatureName Sysmon
    if ($feature.State -ne 'Enabled') {
        throw 'Enable the inbox Sysmon Windows optional feature before applying this profile.'
    }
    $sysmonPath = Join-Path ([Environment]::SystemDirectory) 'sysmon.exe'
    $signature = Get-AuthenticodeSignature -LiteralPath $sysmonPath
    if ($signature.Status -ne 'Valid' -or
        $signature.SignerCertificate.Subject -notmatch '(?:^|,\s*)CN=Microsoft (?:Windows|Corporation)(?:,|$)') {
        throw 'The inbox Sysmon executable must have a valid Microsoft Windows or Microsoft Corporation signature.'
    }

    $services = @(Get-CimInstance -ClassName Win32_Service -Filter "Name = 'Sysmon' OR Name = 'Sysmon64'")
    if ($services.Count -gt 1) { throw 'More than one Sysmon service is registered.' }
    $operation = '-i'
    if ($services.Count -eq 1) {
        $serviceCommand = [Environment]::ExpandEnvironmentVariables($services[0].PathName)
        $serviceCommand = $serviceCommand -replace '^(\s*"?)\\SystemRoot\\', ('$1' + [IO.Path]::GetDirectoryName([Environment]::SystemDirectory) + '\')
        $nativeCommand = '^\s*(?:"' + [regex]::Escape($sysmonPath) + '"|' + [regex]::Escape($sysmonPath) + ')(?:\s|$)'
        if ($serviceCommand -notmatch $nativeCommand) {
            throw 'The registered Sysmon service does not reference the inbox executable.'
        }
        $operation = '-c'
    }

    & $sysmonPath $operation $configurationPath | Out-Host
    if ($LASTEXITCODE -ne 0) { throw "Inbox Sysmon returned exit code $LASTEXITCODE." }

    $running = @(Get-Service -Name Sysmon, Sysmon64 -ErrorAction SilentlyContinue | Where-Object Status -EQ Running)
    $eventLog = Get-WinEvent -ListLog 'Microsoft-Windows-Sysmon/Operational'
    if ($running.Count -ne 1 -or -not $eventLog.IsEnabled) {
        throw 'Inbox Sysmon did not report a running service and enabled Operational log after applying the profile.'
    }
    $result.operation = if ($operation -ceq '-i') { 'Installed' } else { 'Updated' }
    $result.eventLog = $eventLog.LogName
    [pscustomobject]$result
} finally {
    $stream.Dispose()
}
