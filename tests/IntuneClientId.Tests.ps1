#requires -Version 7.6
Describe 'Standalone Intune entry points validate the delegated client before Graph access' {
    BeforeAll {
        $scripts = Join-Path $PSScriptRoot '../scripts'
        $group = '33333333-3333-4333-8333-333333333333'
        $tenant = '22222222-2222-4222-8222-222222222222'
        $remediation = Join-Path $TestDrive 'remediation.json'
        $ama = Join-Path $TestDrive 'ama.json'
        $common = @{
            template = 'azd-sysmon'; status = 'assigned'; adoptedExisting = $false; groupId = $group
            tenantId = $tenant; account = 'operator@example.test'; environmentName = 'client-fixture'
        }
        ($common + @{ objectType = 'intune-device-health-script'; scriptId = $group }) |
            ConvertTo-Json | Set-Content -LiteralPath $remediation
        ($common + @{ objectType = 'intune-windows-msi-application'; applicationId = $group }) |
            ConvertTo-Json | Set-Content -LiteralPath $ama
    }

    It 'rejects an unusable client before package or SDK work (<ErrorPattern>)' -ForEach @(
        @{ ClientId = ''; ErrorPattern = '*client ID is required*' },
        @{ ClientId = 'not-a-guid'; ErrorPattern = '*nonempty application (client) GUID*' },
        @{ ClientId = '00000000-0000-0000-0000-000000000000'; ErrorPattern = '*nonempty application (client) GUID*' },
        @{ ClientId = '14D82EEC-204B-4C2F-B7E8-296A70DAB67E'; ErrorPattern = '*SDK app ID is reserved*' }
    ) {
        Mock Import-Module { throw 'Graph SDK import tripwire.' }
        foreach ($kind in 'Remediation','AmaApplication') {
            { & (Join-Path $scripts "Deploy-Intune$kind.ps1") -GroupId $group -TenantId $tenant -ExpectedClientId $ClientId } |
                Should -Throw $ErrorPattern
            $statePath = if ($kind -eq 'Remediation') { $remediation } else { $ama }
            { & (Join-Path $scripts "Remove-Intune$kind.ps1") -StatePath $statePath -ExpectedClientId $ClientId } |
                Should -Throw $ErrorPattern
        }
        Should -Invoke Import-Module -Exactly -Times 0
    }
}
