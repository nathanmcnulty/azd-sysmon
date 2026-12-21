BeforeAll {
    $root = Split-Path $PSScriptRoot -Parent
    $script:launcher = Join-Path $root 'scripts/Set-MdeAugmentConfiguration.ps1'
    $profileDirectory = Join-Path $root 'config/mde-augment'
    $pin = Get-Content (Join-Path $profileDirectory 'profile.json') -Raw | ConvertFrom-Json
    $script:configuration = Join-Path $profileDirectory $pin.profiles.noArchive.fileName
}

Describe 'Pinned MDE augment configuration' {
    It 'verifies the exact reviewed XML through the maintained launcher without Windows changes' {
        $receipt = & $script:launcher -VerifyOnly
        $receipt.configuration | Should -BeExactly 'mde-augment'
        $receipt.upstreamCommit | Should -BeExactly 'a45dedb13a43c0d8ea1fc6b580a0ac396fa74457'
        $receipt.sha256 | Should -BeExactly '22d3d408d9435ea5adb166c29f78217fc441a7a9c8dc8900a47eb9a666da57ba'
        $receipt.deletedFileArchiving | Should -BeFalse
        $receipt.schemaVersion | Should -BeExactly '4.91'
        $receipt.PSObject.Properties.Name | Should -Not -Contain 'operation'
    }

    It 'uses the byte-exact upstream recipe only on explicit archival opt-in' {
        $receipt = & $script:launcher -VerifyOnly -AllowDeletedFileArchiving
        $receipt.deletedFileArchiving | Should -BeTrue
        $receipt.sha256 | Should -BeExactly '1628eca0588c1ae5963549b70b4f65b5ce1d61deb792f52516866dd1f72bca92'
    }

    It 'changes only the archival rule and directory relative to the exact upstream XML' {
        $profileFolder = Split-Path $script:configuration -Parent
        $path = Join-Path $profileFolder 'sysmonconfig-mde-augment.xml'
        [xml]$upstream = Get-Content $path -Raw
        [xml]$default = Get-Content $script:configuration -Raw
        $upstream.Sysmon.ArchiveDirectory | Should -BeExactly 'Sysmon'
        $upstream.SelectNodes('/Sysmon/EventFiltering/RuleGroup/FileDelete[@onmatch="exclude"]').Count | Should -Be 1
        $null = $upstream.DocumentElement.RemoveChild($upstream.SelectSingleNode('/Sysmon/ArchiveDirectory'))
        $filter = $upstream.SelectSingleNode('/Sysmon/EventFiltering/RuleGroup/FileDelete')
        $filter.RemoveAll()
        $filter.SetAttribute('onmatch', 'include')
        $filter.IsEmpty = $true
        $default.OuterXml | Should -BeExactly $upstream.OuterXml
    }

    It 'rejects a re-pinned default that permits archival' {
        $scratch = Join-Path $TestDrive 're-pinned'
        $scriptDirectory = New-Item -Path (Join-Path $scratch 'scripts') -ItemType Directory -Force
        $configDirectory = New-Item -Path (Join-Path $scratch 'config/mde-augment') -ItemType Directory -Force
        Copy-Item -LiteralPath $script:launcher -Destination $scriptDirectory.FullName
        $unsafeDefault = Join-Path $configDirectory.FullName $pin.profiles.noArchive.fileName
        Copy-Item -LiteralPath (Join-Path $profileDirectory $pin.profiles.upstream.fileName) -Destination $unsafeDefault
        $changedPin = Get-Content (Join-Path $profileDirectory 'profile.json') -Raw | ConvertFrom-Json
        $changedPin.profiles.noArchive.sha256 = (Get-FileHash $unsafeDefault).Hash.ToLowerInvariant()
        $changedPin | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath (Join-Path $configDirectory.FullName 'profile.json')
        { & (Join-Path $scriptDirectory.FullName 'Set-MdeAugmentConfiguration.ps1') -VerifyOnly } |
            Should -Throw '*must explicitly disable deleted-file archiving*'
    }

    It 'refuses XML with changed bytes before attempting Windows configuration' {
        $scratch = Join-Path $TestDrive 'fixture'
        $scriptDirectory = New-Item -Path (Join-Path $scratch 'scripts') -ItemType Directory -Force
        $configDirectory = New-Item -Path (Join-Path $scratch 'config/mde-augment') -ItemType Directory -Force
        Copy-Item -LiteralPath $script:launcher -Destination $scriptDirectory.FullName
        Copy-Item -LiteralPath (Join-Path $profileDirectory 'profile.json') -Destination $configDirectory.FullName
        $changed = Join-Path $configDirectory.FullName $pin.profiles.noArchive.fileName
        Copy-Item -LiteralPath $script:configuration -Destination $changed
        Add-Content -LiteralPath $changed -Value '<!-- tampered -->'
        { & (Join-Path $scriptDirectory.FullName 'Set-MdeAugmentConfiguration.ps1') } |
            Should -Throw '*hash does not match the pinned profile*'
    }
}

Describe 'Inbox Sysmon configuration and channel receipts' {
    BeforeAll {
        $launcherPath = Join-Path (Split-Path $PSScriptRoot -Parent) 'scripts/Set-MdeAugmentConfiguration.ps1'
        $program = [Management.Automation.Language.Parser]::ParseFile($launcherPath, [ref]$null, [ref]$null)
        $definition = $program.Find({
            param($node)
            $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -ceq 'Confirm-MdeAugmentReadback'
        }, $false)
        . ([scriptblock]::Create($definition.Extent.Text))

        if (-not (Get-Command Get-WinEvent -ErrorAction SilentlyContinue)) {
            Set-Item -Path Function:Get-WinEvent -Value {
                [CmdletBinding()]param([string]$ListLog)
                throw "Unexpected real channel read: $ListLog"
            }
        }
        $script:expectedHash = '22d3d408d9435ea5adb166c29f78217fc441a7a9c8dc8900a47eb9a666da57ba'
        $script:expectedFile = 'sysmonconfig-mde-augment-no-archive.xml'
        $script:readbackExe = Join-Path $TestDrive 'inert-sysmon.ps1'
        $script:readbackArguments = @{
            SysmonPath = $script:readbackExe
            ExpectedHash = $script:expectedHash
            ExpectedFile = $script:expectedFile
        }
    }

    BeforeEach {
        @'
if ($args.Count -ne 1 -or $args[0] -cne '-c') { throw 'Only the read-only configuration query is permitted.' }
' - Config file:     "C:\test path\sysmonconfig-mde-augment-no-archive.xml"'
' - Config hash:     SHA256=22D3D408D9435EA5ADB166C29F78217FC441A7A9C8DC8900A47EB9A666DA57BA'
exit 0
'@ | Set-Content -LiteralPath $script:readbackExe
    }

    It 'returns the exact Operational channel after a matching active configuration and enabled log' {
        Mock Get-WinEvent { [pscustomobject]@{ IsEnabled = $true } }
        Confirm-MdeAugmentReadback @script:readbackArguments | Should -BeExactly 'Microsoft-Windows-Sysmon/Operational'
        Should -Invoke Get-WinEvent -Exactly -Times 1 -ParameterFilter { $ListLog -ceq 'Microsoft-Windows-Sysmon/Operational' }
    }

    It 'reports confirmed configuration separately from an unreadable Operational channel' {
        Mock Get-WinEvent {
            Write-Error -ErrorId LogInfoUnavailable -Message 'To access the log start PowerShell with elevated user rights.'
        }
        { Confirm-MdeAugmentReadback @script:readbackArguments } |
            Should -Throw "*confirmed active configuration SHA-256 $script:expectedHash*log could not be read*LogInfoUnavailable*"
    }

    It 'retains a failure when an exact active configuration has a disabled log' {
        Mock Get-WinEvent { [pscustomobject]@{ IsEnabled = $false } }
        { Confirm-MdeAugmentReadback @script:readbackArguments } |
            Should -Throw '*confirmed active configuration*log was unavailable or disabled*'
    }

    It 'fails before channel inspection with an unverified configuration: <Case>' -ForEach @(
        @{ Case = 'different hash'; Change = 'Hash' }
        @{ Case = 'different filename'; Change = 'File' }
        @{ Case = 'nonzero native status'; Change = 'Exit' }
        @{ Case = 'previous filename and digest with wrong current fields'; Change = 'Previous' }
        @{ Case = 'duplicate current filename'; Change = 'DuplicateFile' }
        @{ Case = 'duplicate current digest'; Change = 'DuplicateHash' }
        @{ Case = 'unexpected digest algorithm'; Change = 'Algorithm' }
    ) {
        Mock Get-WinEvent { throw 'Unverified config should stop before querying the channel.' }
        $stub = Get-Content -LiteralPath $script:readbackExe -Raw
        switch ($Change) {
            'Hash' { $stub = $stub.Replace($script:expectedHash.ToUpperInvariant(), ('a' * 64)) }
            'File' { $stub = $stub.Replace($script:expectedFile, 'other.xml') }
            'Exit' { $stub = $stub.Replace('exit 0', 'exit 7') }

            'Previous' {
                $stub = $stub.Replace($script:expectedFile, 'different.xml')
                $stub = $stub.Replace($script:expectedHash.ToUpperInvariant(), ('a' * 64))
                $stub = $stub.Replace('exit 0', "'Previous file: $script:expectedFile'`n'Previous hash: SHA256=$script:expectedHash'`nexit 0")
            }
            'DuplicateFile' {
                $stub = $stub.Replace('exit 0', "'Config file: different.xml'`nexit 0")
            }
            'DuplicateHash' {
                $stub = $stub.Replace('exit 0', "'Config hash: SHA256=$script:expectedHash'`nexit 0")
            }
            'Algorithm' { $stub = $stub.Replace('SHA256=', 'SHA1=') }
        }
        Set-Content -LiteralPath $script:readbackExe -Value $stub
        { Confirm-MdeAugmentReadback @script:readbackArguments } |
            Should -Throw '*active configuration readback did not verify*'
        Should -Invoke Get-WinEvent -Exactly -Times 0
    }
}
