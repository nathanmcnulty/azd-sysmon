#requires -Version 7.6

function ConvertFrom-AzdJsonReceipt {
    param(
        [string]$Json,
        [int]$Depth = 100,
        [switch]$AsHashtable
    )

    function Assert-UniqueReceiptProperties($Element) {
        if ($Element.ValueKind -eq [Text.Json.JsonValueKind]::Object) {
            $names = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
            foreach ($property in $Element.EnumerateObject()) {
                if (-not $names.Add($property.Name)) { throw 'Receipt JSON contains duplicate members.' }
                Assert-UniqueReceiptProperties $property.Value
            }
        } elseif ($Element.ValueKind -eq [Text.Json.JsonValueKind]::Array) {
            foreach ($item in $Element.EnumerateArray()) { Assert-UniqueReceiptProperties $item }
        }
    }

    $options = [Text.Json.JsonDocumentOptions]::new()
    $options.MaxDepth = $Depth
    $document = [Text.Json.JsonDocument]::Parse($Json, $options)
    try {
        if ($document.RootElement.ValueKind -ne [Text.Json.JsonValueKind]::Object) {
            throw 'Receipt JSON must contain one object.'
        }
        Assert-UniqueReceiptProperties $document.RootElement
        if ($AsHashtable) {
            return ConvertFrom-Json -InputObject $Json -AsHashtable -Depth $Depth -DateKind String -ErrorAction Stop
        }
        return ConvertFrom-Json -InputObject $Json -Depth $Depth -ErrorAction Stop
    } finally { $document.Dispose() }
}

function Assert-AzdCleanupObjectReceipt {
    param($Receipt, [string]$ObjectType, [string[]]$ActiveStatuses)

    if (-not [object]::Equals($Receipt.template, 'azd-sysmon') -or
        -not [object]::Equals($Receipt.objectType, $ObjectType)) {
        throw 'The object receipt does not belong to the expected azd-sysmon object type.'
    }
    if ([object]::Equals($Receipt.status, 'removed')) { return }
    if ($Receipt.status -isnot [string] -or [Array]::IndexOf($ActiveStatuses, $Receipt.status) -lt 0 -or
        $Receipt.adoptedExisting -isnot [bool]) {
        throw 'The object receipt has an unsupported status or lacks a boolean adoption decision.'
    }
}

function Resolve-AzdSysmonGraphClientId {
    param([string]$Value)

    if ([string]::IsNullOrWhiteSpace($Value)) {
        throw 'A delegated Graph client ID is required. Set AZD_SYSMON_GRAPH_CLIENT_ID or pass -ExpectedClientId.'
    }
    $clientId = [guid]::Empty
    if (-not [guid]::TryParse($Value, [ref] $clientId) -or $clientId -eq [guid]::Empty) {
        throw 'AZD_SYSMON_GRAPH_CLIENT_ID or -ExpectedClientId must be a nonempty application (client) GUID.'
    }
    if ($clientId -eq [guid]'14d82eec-204b-4c2f-b7e8-296a70dab67e') {
        throw 'Set AZD_SYSMON_GRAPH_CLIENT_ID or -ExpectedClientId to your Intune public-client app. The shared Microsoft Graph PowerShell SDK app ID is reserved.'
    }
    return $clientId
}

function Assert-AzdIntuneReceiptGraphClient {
    param($Receipt, [guid]$ClientId)

    $recordedClient = $Receipt.PSObject.Properties['graphClientId']
    if ($null -eq $recordedClient) { return } # Older receipts did not record the client.
    $parsed = [guid]::Empty
    if ($recordedClient.Value -isnot [string] -or
        -not [guid]::TryParse($recordedClient.Value, [ref] $parsed) -or $parsed -ne $ClientId) {
        throw 'The selected Graph client ID does not match the active Intune receipt. Use the recorded app registration or reconcile the receipt separately.'
    }
}

function Get-AzdPriorAdoption {
    param([string]$Path, [string]$ObjectType, [string[]]$ActiveStatuses, [hashtable]$Target, [guid]$GraphClientId)

    if (-not (Test-Path -LiteralPath $Path)) { return $false }
    $receipt = Read-AzdJsonReceipt -Path $Path
    Assert-AzdCleanupObjectReceipt -Receipt $receipt -ObjectType $ObjectType -ActiveStatuses $ActiveStatuses
    if ([object]::Equals($receipt.status, 'removed')) { return $false }
    if ($PSBoundParameters.ContainsKey('GraphClientId')) {
        Assert-AzdIntuneReceiptGraphClient -Receipt $receipt -ClientId $GraphClientId
    }

    foreach ($field in $Target.Keys) {
        $value = $receipt.PSObject.Properties[$field]?.Value
        $expected = $Target[$field]
        $comparison = if ($field -eq 'environmentName') { [StringComparison]::Ordinal } else { [StringComparison]::OrdinalIgnoreCase }
        if ($value -isnot [string] -or [string]::IsNullOrWhiteSpace($expected) -or
            -not [string]::Equals($value, $expected, $comparison)) {
            throw 'The active receipt does not match the selected target. Reconcile the prior receipt before publishing.'
        }
    }
    return $receipt.adoptedExisting
}

function Test-AzdReceiptHttpNotFound {
    param([Parameter(Mandatory)][Management.Automation.ErrorRecord]$ErrorRecord)
    $exception = $ErrorRecord.Exception
    $response = $exception.PSObject.Properties['Response']?.Value
    $status = if ($null -ne $response) { $response.PSObject.Properties['StatusCode']?.Value }
        elseif ($exception -is [Net.Http.HttpRequestException]) { $exception.StatusCode }
    return ($status -is [int] -or $status -is [Net.HttpStatusCode]) -and $status -eq 404
}

function Read-AzdJsonReceipt {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path
    )

    $fullPath = [IO.Path]::GetFullPath($Path)
    try {
        $json = [IO.File]::ReadAllText($fullPath)
        return ConvertFrom-AzdJsonReceipt -Json $json
    } catch {
        $previousPath = "$fullPath.previous"
        $recoveryHint = if ([IO.File]::Exists($previousPath)) {
            " A previous version exists at '$previousPath'; review it explicitly before recovery. It was not loaded automatically."
        } else {
            ''
        }
        throw "The receipt at '$fullPath' contains invalid or truncated JSON and was not used.$recoveryHint"
    }
}

function Write-AzdJsonReceipt {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory, ValueFromPipeline)][AllowNull()]$InputObject,
        [ValidateRange(2, 100)][int]$Depth = 8
    )

    $fullPath = [IO.Path]::GetFullPath($Path)
    $directory = [IO.Path]::GetDirectoryName($fullPath)
    if ([string]::IsNullOrWhiteSpace($directory)) {
        throw "The receipt path '$Path' does not have a parent directory."
    }
    [IO.Directory]::CreateDirectory($directory) | Out-Null

    $leafName = [IO.Path]::GetFileName($fullPath)
    $candidatePath = Join-Path $directory ('.{0}.{1}.candidate' -f $leafName, [guid]::NewGuid().ToString('N'))
    $candidateValidated = $false

    try {
        $json = ConvertTo-Json -InputObject $InputObject -Depth $Depth -ErrorAction Stop
        $encoding = New-Object Text.UTF8Encoding($false)
        $bytes = $encoding.GetBytes($json + [Environment]::NewLine)
        $stream = New-Object IO.FileStream($candidatePath, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None)
        try {
            $stream.Write($bytes, 0, $bytes.Length)
            $stream.Flush($true)
        } finally {
            $stream.Dispose()
        }

        $null = Read-AzdJsonReceipt -Path $candidatePath
        $candidateValidated = $true

        if ([IO.File]::Exists($fullPath)) {
            [IO.File]::Replace($candidatePath, $fullPath, "$fullPath.previous", $true)
        } else {
            [IO.File]::Move($candidatePath, $fullPath)
        }
    } catch {
        if ([IO.File]::Exists($candidatePath)) {
            $kind = if ($candidateValidated) { 'validated recovery candidate' } else { 'temporary candidate' }
            throw "Could not safely replace receipt '$fullPath'. The $kind was preserved at '$candidatePath'. $($_.Exception.Message)"
        }
        throw
    }
}
