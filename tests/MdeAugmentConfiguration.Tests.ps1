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
