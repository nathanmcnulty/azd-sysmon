#requires -Version 7.6
BeforeAll {
    $sourceRoot = Split-Path -Parent $PSScriptRoot
    function Connect-AzdGraphSession { param($TenantId, $ExpectedAccount, $ExpectedClientId, $Scopes, $ProbeUri, [switch]$AllowInteractive, [switch]$AllowContextReplacement) }
    function Invoke-MgGraphRequest { param($Method, $Uri, $Headers, $Body) }
    function New-GraphNotFoundException {
        $exception = [System.Exception]::new('Response status code does not indicate success: NotFound (Not Found).')
        $exception | Add-Member -MemberType NoteProperty -Name Response -Value ([pscustomobject]@{ StatusCode = 404 }) -Force
        return $exception
    }
}

Describe 'azd down receipt cleanup' {
    BeforeEach {
        $root = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $scriptRoot = Join-Path $root 'scripts'
        $receiptRoot = Join-Path $root '.azure/cleanup-test'
        New-Item -ItemType Directory -Path $scriptRoot, $receiptRoot -Force | Out-Null
        Copy-Item (Join-Path $sourceRoot 'scripts/Pre-Down.ps1') (Join-Path $scriptRoot 'Pre-Down.ps1')
        Copy-Item (Join-Path $sourceRoot 'scripts/Azd.Receipt.ps1') (Join-Path $scriptRoot 'Azd.Receipt.ps1')
        $script:preDown = Join-Path $scriptRoot 'Pre-Down.ps1'
        $script:savedEnvironment = @{}
        Get-ChildItem Env: | Where-Object { $_.Name -match '^AZD_SYSMON_|^AZURE_' } | ForEach-Object {
            $script:savedEnvironment[$_.Name] = $_.Value
            [Environment]::SetEnvironmentVariable($_.Name, $null, 'Process')
        }
        $env:AZURE_ENV_NAME = 'cleanup-test'
        $env:AZD_SYSMON_GRAPH_CLIENT_ID = '44444444-4444-4444-8444-444444444444'
        $env:AZD_SYSMON_PRESERVE_EXTERNAL_RESOURCES = 'false'
        $env:AZD_SYSMON_REMOVE_ADOPTED_EXTERNAL_RESOURCES = 'false'
        $env:AZD_SYSMON_REMOVE_CLIENT_AMA_ASSOCIATION = 'false'
        $env:AZD_SYSMON_CONFIRM_TENANT_SCOPE = 'not-confirmed'
        $env:AZD_SYSMON_ACKNOWLEDGE_DANGLING_CLIENT_AMA_ASSOCIATION = 'not-acknowledged'
    }

    AfterEach {
        Get-ChildItem Env: | Where-Object { $_.Name -match '^AZD_SYSMON_|^AZURE_' } | ForEach-Object {
            [Environment]::SetEnvironmentVariable($_.Name, $null, 'Process')
        }
        foreach ($key in $script:savedEnvironment.Keys) {
            [Environment]::SetEnvironmentVariable($key, $script:savedEnvironment[$key], 'Process')
        }
    }

    It 'dispatches cleanup through each receipt-bound helper and records removed state' {
        $env:AZD_SYSMON_GRAPH_CLIENT_ID = '44444444-4444-4444-8444-444444444444'
        foreach ($helper in 'Remove-IntuneRemediation.ps1', 'Remove-IntuneAmaApplication.ps1', 'Remove-LiveResponseScript.ps1') {
            @'
param([string]$StatePath, [switch]$RemoveAdopted, [string]$ExpectedClientId)
if ($PSCommandPath -like '*Remove-Intune*' -and $ExpectedClientId -ne $env:AZD_SYSMON_GRAPH_CLIENT_ID) {
    throw 'Intune cleanup did not receive the configured Graph client.'
}
$receipt = Get-Content -LiteralPath $StatePath -Raw | ConvertFrom-Json
$receipt.status = 'removed'
$receipt | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $StatePath -Encoding UTF8
Add-Content -LiteralPath (Join-Path (Split-Path -Parent $StatePath) 'cleanup.log') -Value (Split-Path -Leaf $PSCommandPath)
'@ | Set-Content -LiteralPath (Join-Path $scriptRoot $helper) -Encoding UTF8
        }

        $common = @{
            template = 'azd-sysmon'
            tenantId = '22222222-2222-4222-8222-222222222222'
            environmentName = 'cleanup-test'
            account = 'operator@example.test'
            adoptedExisting = $false
        }
        ($common + @{ objectType = 'intune-device-health-script'; scriptId = '11111111-1111-4111-8111-111111111111'; groupId = '33333333-3333-4333-8333-333333333333'; status = 'assigned' } | ConvertTo-Json) | Set-Content -LiteralPath (Join-Path $receiptRoot 'azd-sysmon-intune-state.json')
        ($common + @{ objectType = 'intune-windows-msi-application'; applicationId = '44444444-4444-4444-8444-444444444444'; groupId = '33333333-3333-4333-8333-333333333333'; status = 'assigned' } | ConvertTo-Json) | Set-Content -LiteralPath (Join-Path $receiptRoot 'azd-sysmon-ama-application-state.json')
        ($common + @{ objectType = 'defender-live-response-library-file'; fileName = 'Install-Sysmon.ps1'; fileId = 'file-1'; status = 'published' } | ConvertTo-Json) | Set-Content -LiteralPath (Join-Path $receiptRoot 'azd-sysmon-live-response-state.json')
        @{
            template = 'azd-sysmon'
            environmentName = 'cleanup-test'
            azureSubscriptionId = '11111111-1111-4111-8111-111111111111'
            azureTenantId = '22222222-2222-4222-8222-222222222222'
            intuneRemediation = $true
            intuneAmaApplication = $true
            liveResponseLibrary = $true
            vmDcrAssociated = $false
            clientAmaTenantScope = $false
            clientAmaAssociationAttempted = $false
        } | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $receiptRoot 'azd-sysmon-state.json')

        & $preDown

        $log = Get-Content -LiteralPath (Join-Path $receiptRoot 'cleanup.log')
        $log | Should -Contain 'Remove-IntuneRemediation.ps1'
        $log | Should -Contain 'Remove-IntuneAmaApplication.ps1'
        $log | Should -Contain 'Remove-LiveResponseScript.ps1'
        $state = Get-Content -LiteralPath (Join-Path $receiptRoot 'azd-sysmon-state.json') -Raw | ConvertFrom-Json
        $state.intuneRemediation | Should -BeFalse
        $state.intuneAmaApplication | Should -BeFalse
        $state.liveResponseLibrary | Should -BeFalse
    }

    It 'refuses a VM association receipt that has no VM resource IDs' {
        @{
            template = 'azd-sysmon'
            environmentName = 'cleanup-test'
            azureSubscriptionId = '11111111-1111-4111-8111-111111111111'
            azureTenantId = '22222222-2222-4222-8222-222222222222'
            associationName = 'azd-sysmon-cleanup-test'
            dcrId = '/subscriptions/11111111-1111-4111-8111-111111111111/resourceGroups/test/providers/Microsoft.Insights/dataCollectionRules/test'
            vmResourceIds = @()
            vmDcrAssociated = $true
        } | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $receiptRoot 'azd-sysmon-state.json')

        { & $preDown } | Should -Throw '*records no VM resource IDs*'
    }

    It 'refuses to delete the resource group when an external object receipt is missing' {
        foreach ($case in @(
            @{ flag = 'intuneRemediation'; message = 'Intune Remediation' }
            @{ flag = 'intuneAmaApplication'; message = 'Intune AMA application' }
            @{ flag = 'liveResponseLibrary'; message = 'Live Response file' }
        )) {
            $state = @{
                template = 'azd-sysmon'
                environmentName = 'cleanup-test'
                azureSubscriptionId = '11111111-1111-4111-8111-111111111111'
                azureTenantId = '22222222-2222-4222-8222-222222222222'
                intuneRemediation = $false
                intuneAmaApplication = $false
                liveResponseLibrary = $false
                vmDcrAssociated = $false
                clientAmaTenantScope = $false
                clientAmaAssociationAttempted = $false
            }
            $state[$case.flag] = $true
            $state | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $receiptRoot 'azd-sysmon-state.json')

            { & $preDown } | Should -Throw "*$($case.message)*object receipt is missing*"
        }
    }

    It 'rejects a corrupt main receipt before dispatching cleanup' {
        $statePath = Join-Path $receiptRoot 'azd-sysmon-state.json'
        [IO.File]::WriteAllText($statePath, 'not-json')
        $before = [IO.File]::ReadAllBytes($statePath)

        { & $preDown } | Should -Throw '*invalid or truncated JSON*'

        [Convert]::ToBase64String([IO.File]::ReadAllBytes($statePath)) | Should -BeExactly ([Convert]::ToBase64String($before))
        Test-Path -LiteralPath (Join-Path $receiptRoot 'cleanup.log') | Should -BeFalse
    }

    It 'rejects corrupt child receipts before provider cleanup' {
        foreach ($helper in 'Remove-IntuneRemediation.ps1', 'Remove-IntuneAmaApplication.ps1', 'Remove-LiveResponseScript.ps1') {
            Copy-Item (Join-Path $sourceRoot "scripts/$helper") (Join-Path $scriptRoot $helper)
        }

        foreach ($case in @(
            @{ flag = 'intuneRemediation'; file = 'azd-sysmon-intune-state.json' }
            @{ flag = 'intuneAmaApplication'; file = 'azd-sysmon-ama-application-state.json' }
            @{ flag = 'liveResponseLibrary'; file = 'azd-sysmon-live-response-state.json' }
        )) {
            Get-ChildItem -LiteralPath $receiptRoot -File | Remove-Item -Force
            $state = @{
                template = 'azd-sysmon'
                environmentName = 'cleanup-test'
                azureSubscriptionId = '11111111-1111-4111-8111-111111111111'
                azureTenantId = '22222222-2222-4222-8222-222222222222'
                intuneRemediation = $false
                intuneAmaApplication = $false
                liveResponseLibrary = $false
                vmDcrAssociated = $false
                clientAmaTenantScope = $false
                clientAmaAssociationAttempted = $false
            }
            $state[$case.flag] = $true
            $statePath = Join-Path $receiptRoot 'azd-sysmon-state.json'
            $state | ConvertTo-Json | Set-Content -LiteralPath $statePath
            $childPath = Join-Path $receiptRoot $case.file
            [IO.File]::WriteAllText($childPath, '{"template":')
            $stateBefore = [IO.File]::ReadAllBytes($statePath)
            $childBefore = [IO.File]::ReadAllBytes($childPath)

            { & $preDown } | Should -Throw '*invalid or truncated JSON*'

            [Convert]::ToBase64String([IO.File]::ReadAllBytes($statePath)) | Should -BeExactly ([Convert]::ToBase64String($stateBefore))
            [Convert]::ToBase64String([IO.File]::ReadAllBytes($childPath)) | Should -BeExactly ([Convert]::ToBase64String($childBefore))
        }
    }

    It 'blocks all helper calls if a later child receipt has <label>' -ForEach @(
        @{ label='ambiguous JSON'; tail='"status":"assigned","Status":"removed"'; expected='*invalid or truncated JSON*' }
        @{ label='a non-scalar terminal status'; tail='"status":["removed"]'; expected='*unsupported status*' }
        @{ label='a missing adoption decision'; tail='"status":"assigned"'; expected='*boolean adoption decision*' }
    ) {
        $first = Join-Path $receiptRoot 'azd-sysmon-intune-state.json'
        $second = Join-Path $receiptRoot 'azd-sysmon-ama-application-state.json'
        $state = Join-Path $receiptRoot 'azd-sysmon-state.json'
        $marker = Join-Path $receiptRoot 'cleanup.log'
        @'
param($StatePath)
Set-Content -LiteralPath (Join-Path (Split-Path -Parent $StatePath) 'cleanup.log') -Value 'helper called'
'@ | Set-Content -LiteralPath (Join-Path $scriptRoot 'Remove-IntuneRemediation.ps1')
        Copy-Item (Join-Path $sourceRoot 'scripts/Remove-IntuneAmaApplication.ps1') $scriptRoot
        @{
            template='azd-sysmon'; environmentName='cleanup-test'; intuneRemediation=$true; intuneAmaApplication=$true
        } | ConvertTo-Json | Set-Content -LiteralPath $state
        '{"template":"azd-sysmon","environmentName":"cleanup-test","objectType":"intune-device-health-script","status":"assigned","adoptedExisting":false}' |
            Set-Content -LiteralPath $first
        ('{"template":"azd-sysmon","environmentName":"cleanup-test","objectType":"intune-windows-msi-application",'+$tail+'}') |
            Set-Content -LiteralPath $second
        $before = Get-FileHash -LiteralPath $first,$second,$state
        { & $preDown } | Should -Throw $expected
        Test-Path -LiteralPath $marker | Should -BeFalse
        foreach ($entry in $before) {
            (Get-FileHash -LiteralPath $entry.Path).Hash | Should -BeExactly $entry.Hash
        }
    }

    It 'continues when receipt-bound helpers already recorded removal' {
        foreach ($helper in 'Remove-IntuneRemediation.ps1', 'Remove-IntuneAmaApplication.ps1', 'Remove-LiveResponseScript.ps1') {
            Copy-Item (Join-Path $sourceRoot "scripts/$helper") (Join-Path $scriptRoot $helper)
        }
        @{ template = 'azd-sysmon'; objectType = 'intune-device-health-script'; environmentName = 'cleanup-test'; status = 'removed'; scriptId = '11111111-1111-4111-8111-111111111111' } |
            ConvertTo-Json | Set-Content -LiteralPath (Join-Path $receiptRoot 'azd-sysmon-intune-state.json')
        @{ template = 'azd-sysmon'; objectType = 'intune-windows-msi-application'; environmentName = 'cleanup-test'; status = 'removed'; applicationId = '44444444-4444-4444-8444-444444444444' } |
            ConvertTo-Json | Set-Content -LiteralPath (Join-Path $receiptRoot 'azd-sysmon-ama-application-state.json')
        @{ template = 'azd-sysmon'; objectType = 'defender-live-response-library-file'; environmentName = 'cleanup-test'; status = 'removed'; fileName = 'Install-Sysmon.ps1' } |
            ConvertTo-Json | Set-Content -LiteralPath (Join-Path $receiptRoot 'azd-sysmon-live-response-state.json')
        @{
            template = 'azd-sysmon'
            environmentName = 'cleanup-test'
            intuneRemediation = $false
            intuneAmaApplication = $false
            liveResponseLibrary = $false
            vmDcrAssociated = $false
            clientAmaTenantScope = $false
            clientAmaAssociationAttempted = $false
        } | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $receiptRoot 'azd-sysmon-state.json')

        { & $preDown } | Should -Not -Throw
        (Get-Content -LiteralPath (Join-Path $receiptRoot 'azd-sysmon-state.json') -Raw | ConvertFrom-Json).recordedUtc | Should -Not -BeNullOrEmpty
    }

    It 'blocks resource-group teardown before other cleanup when the client association may remain' {
        $statePath = Join-Path $receiptRoot 'azd-sysmon-state.json'
        @{
            template = 'azd-sysmon'; environmentName = 'cleanup-test'
            associationName = 'azd-sysmon-cleanup-test'
            clientAmaTenantScope = $true; clientAmaAssociationAttempted = $true
            intuneRemediation = $true; vmDcrAssociated = $false
        } | ConvertTo-Json | Set-Content -LiteralPath $statePath
        $before = Get-Content -LiteralPath $statePath -Raw

        { & $preDown } | Should -Throw '*Client AMA association*may still refer*'

        (Get-Content -LiteralPath $statePath -Raw) | Should -BeExactly $before
    }

    It 'requires the exact association name to acknowledge a retained client association' {
        $statePath = Join-Path $receiptRoot 'azd-sysmon-state.json'
        $env:AZD_SYSMON_PRESERVE_EXTERNAL_RESOURCES = 'true'
        @{
            template = 'azd-sysmon'; environmentName = 'cleanup-test'
            associationName = 'azd-sysmon-cleanup-test'
            clientAmaTenantScope = $true; clientAmaAssociationAttempted = $true
            vmDcrAssociated = $false
        } | ConvertTo-Json | Set-Content -LiteralPath $statePath
        $env:AZD_SYSMON_ACKNOWLEDGE_DANGLING_CLIENT_AMA_ASSOCIATION = 'another-association'
        { & $preDown } | Should -Throw '*Client AMA association*may still refer*'

        $env:AZD_SYSMON_ACKNOWLEDGE_DANGLING_CLIENT_AMA_ASSOCIATION = 'azd-sysmon-cleanup-test'
        { & $preDown } | Should -Not -Throw
        $state = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json
        $state.clientAmaTenantScope | Should -BeTrue
        $state.clientAmaAssociationAttempted | Should -BeTrue
    }

    It 'removes the exact client association before allowing teardown without an acknowledgment' {
        $statePath = Join-Path $receiptRoot 'azd-sysmon-state.json'
        $env:AZD_SYSMON_REMOVE_CLIENT_AMA_ASSOCIATION = 'true'
        $env:AZD_SYSMON_CONFIRM_TENANT_SCOPE = 'I_UNDERSTAND_TENANT_WIDE_SCOPE'
        @{
            template = 'azd-sysmon'; environmentName = 'cleanup-test'
            azureSubscriptionId = '11111111-1111-4111-8111-111111111111'
            azureTenantId = '22222222-2222-4222-8222-222222222222'
            dcrId = '/subscriptions/11111111-1111-4111-8111-111111111111/resourceGroups/test/providers/Microsoft.Insights/dataCollectionRules/test'
            associationName = 'azd-sysmon-cleanup-test'
            clientAmaTenantScope = $true; clientAmaAssociationAttempted = $true
            vmDcrAssociated = $false
        } | ConvertTo-Json | Set-Content -LiteralPath $statePath
        @'
param($Action, $AssociationName, $DcrId, $TenantId, $SubscriptionId, [switch]$ConfirmTenantWideScope)
if ($Action -ne 'Remove' -or $AssociationName -cne 'azd-sysmon-cleanup-test' -or
    $DcrId -cne '/subscriptions/11111111-1111-4111-8111-111111111111/resourceGroups/test/providers/Microsoft.Insights/dataCollectionRules/test' -or
    $TenantId -ne '22222222-2222-4222-8222-222222222222' -or
    $SubscriptionId -ne '11111111-1111-4111-8111-111111111111' -or -not $ConfirmTenantWideScope) {
    throw 'Unexpected client AMA cleanup target.'
}
Set-Content -LiteralPath (Join-Path $PSScriptRoot 'client-ama-removed') -Value 'yes'
'@ | Set-Content -LiteralPath (Join-Path $scriptRoot 'Set-ClientAmaScope.ps1')

        { & $preDown } | Should -Not -Throw
        Test-Path -LiteralPath (Join-Path $scriptRoot 'client-ama-removed') | Should -BeTrue
        $state = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json
        $state.clientAmaTenantScope | Should -BeFalse
        $state.clientAmaAssociationAttempted | Should -BeFalse
    }

    It 'removes the AZD-owned VM association even when tenant resources are preserved' {
        $env:AZURE_SUBSCRIPTION_ID = '11111111-1111-4111-8111-111111111111'
        $env:AZURE_TENANT_ID = '22222222-2222-4222-8222-222222222222'
        @'
param(
    [string[]]$VmResourceIds,
    [string]$DcrId,
    [string]$AssociationName,
    [string]$Action
)
@{ vmResourceIds = $VmResourceIds; dcrId = $DcrId; associationName = $AssociationName; action = $Action } |
    ConvertTo-Json | Set-Content -LiteralPath (Join-Path (Split-Path -Parent $PSScriptRoot) 'association-call.json')
'@ | Set-Content -LiteralPath (Join-Path $scriptRoot 'Associate-AzureVmDcr.ps1') -Encoding UTF8
        function az {
            param([Parameter(ValueFromRemainingArguments)][string[]]$Arguments)
            $global:LASTEXITCODE = 0
            if ($Arguments[0] -eq 'account' -and $Arguments[1] -eq 'show') {
                return '{"id":"11111111-1111-4111-8111-111111111111","tenantId":"22222222-2222-4222-8222-222222222222","environmentName":"AzureCloud"}'
            }
            throw "Unexpected Azure CLI call: $($Arguments -join ' ')"
        }
        $env:AZD_SYSMON_PRESERVE_EXTERNAL_RESOURCES = 'true'
        @{
            template = 'azd-sysmon'
            environmentName = 'cleanup-test'
            azureSubscriptionId = '11111111-1111-4111-8111-111111111111'
            azureTenantId = '22222222-2222-4222-8222-222222222222'
            associationName = 'azd-sysmon-cleanup-test'
            dcrId = '/subscriptions/11111111-1111-4111-8111-111111111111/resourceGroups/test/providers/Microsoft.Insights/dataCollectionRules/test'
            vmResourceIds = @('/subscriptions/11111111-1111-4111-8111-111111111111/resourceGroups/test/providers/Microsoft.Compute/virtualMachines/test')
            vmDcrAssociated = $true
            intuneRemediation = $false
            intuneAmaApplication = $false
            liveResponseLibrary = $false
            clientAmaTenantScope = $false
            clientAmaAssociationAttempted = $false
        } | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $receiptRoot 'azd-sysmon-state.json')

        try {
            & $preDown

            $call = Get-Content -LiteralPath (Join-Path $root 'association-call.json') -Raw | ConvertFrom-Json
            $call.action | Should -Be 'Remove'
            $state = Get-Content -LiteralPath (Join-Path $receiptRoot 'azd-sysmon-state.json') -Raw | ConvertFrom-Json
            $state.vmDcrAssociated | Should -BeFalse
        } finally {
            Remove-Item -LiteralPath Function:\az -ErrorAction SilentlyContinue
        }
    }

    It 'rejects the wrong client on an active <Kind> receipt before connecting' -ForEach @(
        @{ Kind = 'Remediation'; Type = 'intune-device-health-script'; IdKey = 'scriptId' },
        @{ Kind = 'AmaApplication'; Type = 'intune-windows-msi-application'; IdKey = 'applicationId' }
    ) {
        $statePath = Join-Path $receiptRoot 'client-bound.json'
        $receipt = @{
            template = 'azd-sysmon'; objectType = $Type; status = 'assigned'; adoptedExisting = $false
            groupId = '33333333-3333-4333-8333-333333333333'; tenantId = '22222222-2222-4222-8222-222222222222'
            account = 'operator@example.test'; environmentName = 'cleanup-test'
            graphClientId = '55555555-5555-4555-8555-555555555555'
        }
        $receipt[$IdKey] = '11111111-1111-4111-8111-111111111111'
        $receipt | ConvertTo-Json | Set-Content -LiteralPath $statePath
        Mock Connect-AzdGraphSession {}
        { & (Join-Path $sourceRoot "scripts/Remove-Intune$Kind.ps1") -StatePath $statePath } |
            Should -Throw '*does not match the active Intune receipt*'
        Should -Invoke Connect-AzdGraphSession -Times 0 -Exactly
        (Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json).status | Should -Be 'assigned'
    }

    It 'adds a removed timestamp when an Intune Remediation is already absent' {
        $statePath = Join-Path $receiptRoot 'remediation.json'
        @{
            template = 'azd-sysmon'
            objectType = 'intune-device-health-script'
            scriptId = '11111111-1111-4111-8111-111111111111'
            groupId = '33333333-3333-4333-8333-333333333333'
            tenantId = '22222222-2222-4222-8222-222222222222'
            account = 'operator@example.test'
            environmentName = 'cleanup-test'
            status = 'assigned'
            adoptedExisting = $false
        } | ConvertTo-Json | Set-Content -LiteralPath $statePath
        Mock Import-Module {}
        Mock Connect-AzdGraphSession {}
        Mock Invoke-MgGraphRequest { throw (New-GraphNotFoundException) }

        & (Join-Path $sourceRoot 'scripts/Remove-IntuneRemediation.ps1') -StatePath $statePath -ExpectedClientId '44444444-4444-4444-8444-444444444444'
        Should -Invoke Connect-AzdGraphSession -Times 1 -Exactly -ParameterFilter { $ExpectedClientId -eq '44444444-4444-4444-8444-444444444444' }

        $receipt = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json
        $receipt.status | Should -Be 'removed'
        $receipt.removedUtc | Should -Not -BeNullOrEmpty
    }

    It 'adds a removed timestamp when an Intune AMA application is already absent' {
        $statePath = Join-Path $receiptRoot 'ama.json'
        @{
            template = 'azd-sysmon'
            objectType = 'intune-windows-msi-application'
            applicationId = '44444444-4444-4444-8444-444444444444'
            groupId = '33333333-3333-4333-8333-333333333333'
            tenantId = '22222222-2222-4222-8222-222222222222'
            account = 'operator@example.test'
            environmentName = 'cleanup-test'
            status = 'assigned'
            adoptedExisting = $false
        } | ConvertTo-Json | Set-Content -LiteralPath $statePath
        Mock Import-Module {}
        Mock Connect-AzdGraphSession {}
        Mock Invoke-MgGraphRequest { throw (New-GraphNotFoundException) }

        & (Join-Path $sourceRoot 'scripts/Remove-IntuneAmaApplication.ps1') -StatePath $statePath

        $receipt = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json
        $receipt.status | Should -Be 'removed'
        $receipt.removedUtc | Should -Not -BeNullOrEmpty
    }

    It 'keeps an active <kind> receipt after <label> and sends no DELETE' -ForEach @(
        @{kind='Remediation'; type='intune-device-health-script'; idField='scriptId'; label='typed forbidden with misleading text'; responseCode=403}
        @{kind='AmaApplication'; type='intune-windows-msi-application'; idField='applicationId'; label='untyped not-found text'; responseCode=$null}
    ) {
        $statePath = Join-Path $receiptRoot 'object.json'
        $receipt = @{
            template='azd-sysmon'; objectType=$type; environmentName='cleanup-test'; status='assigned'; account='operator@example.test'
            tenantId='22222222-2222-4222-8222-222222222222'; groupId='33333333-3333-4333-8333-333333333333'; adoptedExisting=$false
        }
        $receipt[$idField] = '44444444-4444-4444-8444-444444444444'
        $receipt | ConvertTo-Json | Set-Content -LiteralPath $statePath
        $before = (Get-FileHash -LiteralPath $statePath).Hash
        Mock Import-Module {}
        Mock Connect-AzdGraphSession {}
        Mock Invoke-MgGraphRequest {
            $exception = [Exception]::new('Synthetic transport diagnostic with an unrelated ResourceNotFound (404) reference.')
            if ($null -ne $responseCode) {
                $exception | Add-Member -NotePropertyName Response -NotePropertyValue ([pscustomobject]@{ StatusCode=$responseCode })
            }
            throw $exception
        }

        { & (Join-Path $sourceRoot "scripts/Remove-Intune$kind.ps1") -StatePath $statePath } | Should -Throw '*Synthetic transport diagnostic*'
        Should -Invoke Invoke-MgGraphRequest -Exactly 1 -ParameterFilter { $Method -eq 'GET' }
        Should -Invoke Invoke-MgGraphRequest -Exactly 0 -ParameterFilter { $Method -eq 'DELETE' }
        (Get-FileHash -LiteralPath $statePath).Hash | Should -BeExactly $before
        Test-Path -LiteralPath "$statePath.previous" | Should -BeFalse
    }

    It 'deletes an owned Intune AMA application through the device app management endpoint' {
        $statePath = Join-Path $receiptRoot 'ama.json'
        $applicationId = '44444444-4444-4444-8444-444444444444'
        $groupId = '33333333-3333-4333-8333-333333333333'
        @{
            template = 'azd-sysmon'
            objectType = 'intune-windows-msi-application'
            applicationId = $applicationId
            groupId = $groupId
            tenantId = '22222222-2222-4222-8222-222222222222'
            account = 'operator@example.test'
            environmentName = 'cleanup-test'
            status = 'assigned'
            adoptedExisting = $false
        } | ConvertTo-Json | Set-Content -LiteralPath $statePath
        Mock Import-Module {}
        Mock Connect-AzdGraphSession {}
        Mock Invoke-MgGraphRequest {
            if ($Method -eq 'GET' -and $Uri -match '/deviceAppManagement/mobileApps/[^/]+$') {
                return @{ '@odata.type' = '#microsoft.graph.windowsMobileMSI'; displayName = 'Azure Monitor Agent (azd-sysmon)'; description = 'Managed by azd-sysmon. The package is an SHA-256-pinned Microsoft Azure Monitor Agent Windows client MSI.' }
            }
            if ($Method -eq 'GET' -and $Uri -match '/assignments\?\$top=100$') {
                return @{ value = @(@{ target = @{ '@odata.type' = '#microsoft.graph.groupAssignmentTarget'; groupId = $groupId } }) }
            }
            if ($Method -eq 'DELETE') { return @{} }
            throw "Unexpected Graph request: $Method $Uri"
        }

        & (Join-Path $sourceRoot 'scripts/Remove-IntuneAmaApplication.ps1') -StatePath $statePath

        Should -Invoke Invoke-MgGraphRequest -Times 1 -Exactly -ParameterFilter { $Method -eq 'GET' -and $Uri -eq "https://graph.microsoft.com/v1.0/deviceAppManagement/mobileApps/$applicationId" }
        Should -Invoke Invoke-MgGraphRequest -Times 1 -Exactly -ParameterFilter { $Method -eq 'GET' -and $Uri -eq "https://graph.microsoft.com/v1.0/deviceAppManagement/mobileApps/$applicationId/assignments?`$top=100" }
        Should -Invoke Invoke-MgGraphRequest -Times 1 -Exactly -ParameterFilter { $Method -eq 'DELETE' -and $Uri -eq "https://graph.microsoft.com/v1.0/deviceAppManagement/mobileApps/$applicationId" }
        (Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json).status | Should -Be 'removed'
        $removedHash = (Get-FileHash -LiteralPath $statePath).Hash
        & (Join-Path $sourceRoot 'scripts/Remove-IntuneAmaApplication.ps1') -StatePath $statePath
        Should -Invoke Connect-AzdGraphSession -Times 1 -Exactly
        Should -Invoke Invoke-MgGraphRequest -Times 3 -Exactly
        (Get-FileHash -LiteralPath $statePath).Hash | Should -BeExactly $removedHash
    }
}
