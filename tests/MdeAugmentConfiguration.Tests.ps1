BeforeAll {
    $root = Split-Path $PSScriptRoot -Parent
    $script:launcher = Join-Path $root 'scripts/Set-MdeAugmentConfiguration.ps1'
    $profileDirectory = Join-Path $root 'config/mde-augment'
    $pin = Get-Content (Join-Path $profileDirectory 'profile.json') -Raw | ConvertFrom-Json
    $script:configuration = Join-Path $profileDirectory $pin.fileName
}

Describe 'Pinned MDE augment configuration' {
    It 'verifies the exact reviewed XML through the maintained launcher without Windows changes' {
        $receipt = & $script:launcher -VerifyOnly
        $receipt.configuration | Should -BeExactly 'mde-augment'
        $receipt.upstreamCommit | Should -BeExactly 'a45dedb13a43c0d8ea1fc6b580a0ac396fa74457'
        $receipt.sha256 | Should -BeExactly '1628eca0588c1ae5963549b70b4f65b5ce1d61deb792f52516866dd1f72bca92'
        $receipt.schemaVersion | Should -BeExactly '4.91'
        $receipt.PSObject.Properties.Name | Should -Not -Contain 'operation'
    }

    It 'records the upstream file-delete exclusion rule for rollout review' {
        [xml]$document = Get-Content $script:configuration -Raw
        $document.SelectNodes('/Sysmon/EventFiltering/RuleGroup').Count | Should -Be 26
        $document.SelectNodes('/Sysmon/EventFiltering/RuleGroup/FileDelete[@onmatch="exclude"]').Count | Should -Be 1
    }

    It 'refuses XML with changed bytes before attempting Windows configuration' {
        $scratch = Join-Path $TestDrive 'fixture'
        $scriptDirectory = New-Item -Path (Join-Path $scratch 'scripts') -ItemType Directory -Force
        $configDirectory = New-Item -Path (Join-Path $scratch 'config/mde-augment') -ItemType Directory -Force
        Copy-Item -LiteralPath $script:launcher -Destination $scriptDirectory.FullName
        Copy-Item -LiteralPath (Join-Path $profileDirectory 'profile.json') -Destination $configDirectory.FullName
        $changed = Join-Path $configDirectory.FullName $pin.fileName
        Copy-Item -LiteralPath $script:configuration -Destination $changed
        Add-Content -LiteralPath $changed -Value '<!-- tampered -->'
        { & (Join-Path $scriptDirectory.FullName 'Set-MdeAugmentConfiguration.ps1') } |
            Should -Throw '*hash does not match the pinned profile*'
    }
}
