#requires -Version 7.6
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$templateRoot = Split-Path -Parent $PSScriptRoot
. (Join-Path $PSScriptRoot 'Azd.Receipt.ps1')

function ConvertTo-BooleanSetting {
    param([string]$Value)
    return $Value -match '^(?i:true|1|yes|y|on)$'
}

function Get-AzdSetting {
    param([Parameter(Mandatory)][string]$Name)

    $value = [Environment]::GetEnvironmentVariable($Name, 'Process')
    if (-not [string]::IsNullOrWhiteSpace($value)) { return $value }
    if (Get-Command azd -ErrorAction SilentlyContinue) {
        $value = (& azd env get-value $Name 2>$null | Select-Object -Last 1)
        if ($LASTEXITCODE -eq 0 -and -not [string]::IsNullOrWhiteSpace($value) -and $value -ne 'null') { return ([string]$value).Trim() }
    }
    return $null
}

function Get-StatePath {
    param([Parameter(Mandatory)][string]$Name)
    return Join-Path $stateRoot $Name
}

function Read-Receipt {
    param([Parameter(Mandatory)][string]$Path)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $null }
    $receipt = Read-AzdJsonReceipt -Path $Path
    if (-not [object]::Equals($receipt.template, 'azd-sysmon') -or
        -not [object]::Equals($receipt.environmentName, $environmentName)) {
        throw "The state receipt at '$Path' does not belong to the selected AZD environment."
    }
    return $receipt
}

function Invoke-CleanupHelper {
    param(
        [Parameter(Mandatory)][string]$ScriptName,
        [Parameter(Mandatory)][string]$ReceiptPath,
        [switch]$RemoveAdopted
    )

    $helperPath = Join-Path $PSScriptRoot $ScriptName
    if (-not (Test-Path -LiteralPath $helperPath -PathType Leaf)) { throw "Cleanup helper is missing: $helperPath" }
    $parameters = @{ StatePath = $ReceiptPath; RemoveAdopted = $RemoveAdopted }
    if ($ScriptName -in 'Remove-IntuneRemediation.ps1', 'Remove-IntuneAmaApplication.ps1') {
        $parameters.ExpectedClientId = Get-AzdSetting 'AZD_SYSMON_GRAPH_CLIENT_ID'
    }
    & $helperPath @parameters
}

$environmentName = Get-AzdSetting 'AZURE_ENV_NAME'
if ([string]::IsNullOrWhiteSpace($environmentName)) { $environmentName = 'default' }
if ($environmentName -notmatch '^[A-Za-z0-9][A-Za-z0-9_-]{0,63}$') {
    throw "AZURE_ENV_NAME '$environmentName' is not safe for a state-receipt path."
}
$stateRoot = Join-Path $templateRoot (Join-Path '.azure' $environmentName)
$statePath = Get-StatePath 'azd-sysmon-state.json'
if (-not (Test-Path -LiteralPath $statePath -PathType Leaf)) {
    Write-Host 'No azd-sysmon state receipt was found. azd down can continue; no external cleanup will be attempted.' -ForegroundColor Yellow
    exit 0
}

$state = Read-Receipt -Path $statePath
$preserveExternal = ConvertTo-BooleanSetting (Get-AzdSetting 'AZD_SYSMON_PRESERVE_EXTERNAL_RESOURCES')
$removeAdopted = ConvertTo-BooleanSetting (Get-AzdSetting 'AZD_SYSMON_REMOVE_ADOPTED_EXTERNAL_RESOURCES')
$removeClientAma = ConvertTo-BooleanSetting (Get-AzdSetting 'AZD_SYSMON_REMOVE_CLIENT_AMA_ASSOCIATION')
$confirmed = (Get-AzdSetting 'AZD_SYSMON_CONFIRM_TENANT_SCOPE') -eq 'I_UNDERSTAND_TENANT_WIDE_SCOPE'
$clientAmaMayExist = [bool]$state.clientAmaTenantScope -or [bool]$state.clientAmaAssociationAttempted
if ($clientAmaMayExist) {
    if ([string]$state.associationName -notmatch '^[A-Za-z0-9-]{1,64}$') {
        throw 'The recorded client AMA association name is invalid; refusing to delete the AZD resource group.'
    }
    $acknowledgedName = Get-AzdSetting 'AZD_SYSMON_ACKNOWLEDGE_DANGLING_CLIENT_AMA_ASSOCIATION'
    $removalAuthorized = -not $preserveExternal -and $removeClientAma -and $confirmed
    if (-not $removalAuthorized -and $acknowledgedName -cne [string]$state.associationName) {
        throw "Client AMA association '$($state.associationName)' may still refer to the AZD-owned DCR. Remove it with AZD_SYSMON_REMOVE_CLIENT_AMA_ASSOCIATION=true and the tenant-scope confirmation, or set AZD_SYSMON_ACKNOWLEDGE_DANGLING_CLIENT_AMA_ASSOCIATION to that exact association name before azd down."
    }
}
Write-Host 'azd-sysmon cleanup boundary' -ForegroundColor Cyan
Write-Host '  azd down removes the AZD resource group, including the optional Sysmon DCR.'
Write-Host '  Receipt-bound Intune objects, Defender Live Response files, and Azure VM DCR associations are removed here.'
Write-Host '  The tenant monitored object is retained; its named association still requires the exact tenant-wide confirmation.'

if ($preserveExternal) {
    Write-Warning 'AZD_SYSMON_PRESERVE_EXTERNAL_RESOURCES is enabled. Receipt-bound Intune, Defender, and client AMA objects will be retained. The VM association to the AZD-owned DCR is still removed to avoid leaving a dangling reference after the resource group is deleted.'
} else {
    $externalReceipts = @(
        @{ Name = 'Intune Remediation'; Flag = 'intuneRemediation'; Receipt = 'azd-sysmon-intune-state.json'; Type = 'intune-device-health-script'; Active = @('created', 'assigned'); Helper = 'Remove-IntuneRemediation.ps1' }
        @{ Name = 'Intune AMA application'; Flag = 'intuneAmaApplication'; Receipt = 'azd-sysmon-ama-application-state.json'; Type = 'intune-windows-msi-application'; Active = @('created', 'assigned'); Helper = 'Remove-IntuneAmaApplication.ps1' }
        @{ Name = 'Live Response file'; Flag = 'liveResponseLibrary'; Receipt = 'azd-sysmon-live-response-state.json'; Type = 'defender-live-response-library-file'; Active = @('published'); Helper = 'Remove-LiveResponseScript.ps1' }
    )
    $cleanupReceipts = foreach ($external in $externalReceipts) {
        $path = Get-StatePath $external.Receipt
        $objectReceipt = Read-Receipt -Path $path
        if ($null -ne $objectReceipt) {
            Assert-AzdCleanupObjectReceipt -Receipt $objectReceipt -ObjectType $external.Type -ActiveStatuses $external.Active
            $external.Path = $path
            $external
        } elseif ($state.($external.Flag)) {
            throw "The deployment receipt says '$($external.Name)' was attempted or published, but its object receipt is missing; refusing to delete the AZD resource group."
        }
    }
    foreach ($receipt in $cleanupReceipts) {
        Invoke-CleanupHelper -ScriptName $receipt.Helper -ReceiptPath $receipt.Path -RemoveAdopted:$removeAdopted
        $objectReceipt = Read-Receipt -Path $receipt.Path
        Assert-AzdCleanupObjectReceipt -Receipt $objectReceipt -ObjectType $receipt.Type -ActiveStatuses $receipt.Active
        if ([object]::Equals($objectReceipt.status, 'removed')) { $state.($receipt.Flag) = $false }
    }

}

$vmResourceIds = @($state.vmResourceIds | Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) })
if ($state.vmDcrAssociated) {
    if ($vmResourceIds.Count -eq 0) {
        throw 'The deployment receipt says a VM DCR association exists, but it records no VM resource IDs; refusing to guess during cleanup.'
    }
    if ([string]$state.dcrId -notmatch '^/subscriptions/[^/]+/resourceGroups/[^/]+/providers/Microsoft\.Insights/dataCollectionRules/[^/]+$') {
        throw 'The recorded VM DCR association has no valid DCR resource ID; refusing to guess during cleanup.'
    }
    if ([string]$state.associationName -notmatch '^[A-Za-z0-9-]{1,64}$') { throw 'The recorded VM DCR association name is invalid.' }
    $selectedSubscriptionId = Get-AzdSetting 'AZURE_SUBSCRIPTION_ID'
    $selectedTenantId = Get-AzdSetting 'AZURE_TENANT_ID'
    $guidPattern = '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$'
    if ($selectedSubscriptionId -notmatch $guidPattern -or $selectedTenantId -notmatch $guidPattern -or
        $selectedSubscriptionId -ine [string]$state.azureSubscriptionId -or $selectedTenantId -ine [string]$state.azureTenantId) {
        throw 'The selected environment subscription and tenant must match the VM deployment receipt before cleanup.'
    }
    if (([string]$state.dcrId -split '/')[2] -ine $selectedSubscriptionId) { throw 'The recorded DCR is outside the selected subscription.' }
    foreach ($vmResourceId in $vmResourceIds) {
        if ([string]$vmResourceId -notmatch '^/subscriptions/[^/]+/resourceGroups/[^/]+/providers/Microsoft\.Compute/virtualMachines/[^/]+$' -or
            ([string]$vmResourceId -split '/')[2] -ine $selectedSubscriptionId) { throw 'A recorded VM is outside the selected subscription or has an invalid resource ID.' }
    }
    $accountJson = (& az account show --subscription $selectedSubscriptionId --query '{tenantId:tenantId,id:id,environmentName:environmentName}' --output json --only-show-errors) -join [Environment]::NewLine
    if ($LASTEXITCODE -ne 0) { throw 'Azure CLI could not inspect the selected account before VM DCR cleanup.' }
    $account = $accountJson | ConvertFrom-Json
    if ([string]$account.environmentName -cne 'AzureCloud' -or [string]$account.id -ine [string]$state.azureSubscriptionId -or [string]$account.tenantId -ine [string]$state.azureTenantId) {
        throw 'Azure CLI is signed into a different subscription or tenant than the recorded azd-sysmon VM deployment.'
    }
    & (Join-Path $PSScriptRoot 'Associate-AzureVmDcr.ps1') -VmResourceIds $vmResourceIds -DcrId ([string]$state.dcrId) -AssociationName ([string]$state.associationName) -Action Remove
    $state.vmDcrAssociated = $false
}

if ($clientAmaMayExist -and -not $preserveExternal -and $removeClientAma -and $confirmed) {
    & (Join-Path $PSScriptRoot 'Set-ClientAmaScope.ps1') -Action Remove -AssociationName $state.associationName -DcrId $state.dcrId -TenantId $state.azureTenantId -SubscriptionId $state.azureSubscriptionId -ConfirmTenantWideScope
    $state.clientAmaTenantScope = $false
    $state.clientAmaAssociationAttempted = $false
    Write-Host "Removed only the azd-sysmon client AMA DCR association '$($state.associationName)'." -ForegroundColor Green
} elseif ($clientAmaMayExist) {
    Write-Warning "Client AMA tenant-scope association '$($state.associationName)' was retained with the exact dangling-association acknowledgment. Remove it manually before deleting its DCR when possible."
}

$state | Add-Member -MemberType NoteProperty -Name recordedUtc -Value ([DateTime]::UtcNow.ToString('o')) -Force
Write-AzdJsonReceipt -Path $statePath -InputObject $state -Depth 8
