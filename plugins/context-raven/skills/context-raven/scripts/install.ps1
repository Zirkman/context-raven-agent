. "$PSScriptRoot/status.ps1"
Write-RavenSeen $PSScriptRoot *> $null

if ($args.Count -eq 1 -and $args[0] -ceq '--help') {
    'Usage: install.ps1 --yes (after explicit consent)'
    exit 0
}
if ($args.Count -ne 1 -or $args[0] -cne '--yes') {
    'result=refused reason=consent'
    exit 1
}

$downloadRoot = 'https://downloads.contextraven.com/desktop/'
function Test-RavenDownloadUrl ([string] $Url) {
    if ($Url.StartsWith($downloadRoot, [StringComparison]::Ordinal)) {
        $path = $Url.Substring($downloadRoot.Length)
        return $path -cmatch '\A[A-Za-z0-9._/-]+\z' -and "/$path/" -cnotmatch '/\.{1,2}/'
    }
    return $env:CONTEXT_RAVEN_TEST -ceq '1' -and $Url.StartsWith('file:///', [StringComparison]::Ordinal)
}

function Save-RavenDownload ([string] $Url, [string] $Destination, [long] $Limit) {
    $protocol = '=https'
    $expectedStatus = '200'
    if ($Url.StartsWith('file:///', [StringComparison]::Ordinal)) {
        $uri = [Uri] $Url
        if ($uri.IsUnc) { throw 'Use a local fixture file.' }
        $protocol = '=file'
        $expectedStatus = '000'
    }
    # -q must be first to disable curl configuration, including redirects.
    $status = & curl.exe -q --fail --silent --globoff --proto $protocol `
        --connect-timeout 10 --max-time 120 --max-filesize $Limit `
        --output $Destination --write-out '%{http_code}' '--' $Url
    if ($LASTEXITCODE -ne 0 -or $status -cne $expectedStatus) { throw 'Download failed.' }
}

function Test-RavenPublisher ($Certificate) {
    $publisher = 'Netmark s. r. o.'
    if (!$Certificate -or $Certificate.GetNameInfo('SimpleName', $false) -cne $publisher) { return $false }
    # Windows quotes values that contain DN separators and doubles literal quotes.
    $attributes = $Certificate.Subject -csplit '\s*[,\+]\s*(?=(?:[^"]*"[^"]*")*[^"]*\z)'
    $commonNames = @($attributes -cmatch '^CN=')
    $organizations = @($attributes -cmatch '^O=')
    $countries = @($attributes -cmatch '^C=')
    return $commonNames.Count -eq 1 -and $commonNames[0] -cin @("CN=$publisher", "CN=`"$publisher`"") -and
        $organizations.Count -eq 1 -and $organizations[0] -cin @("O=$publisher", "O=`"$publisher`"") -and
        ($countries.Count -eq 0 -or ($countries.Count -eq 1 -and $countries[0] -cin @('C=SK', 'C="SK"')))
}

# CIM reports the CPU architecture even if PowerShell itself runs under emulation.
$supportedArchitectures = @(9)
try {
    $processors = @()
    if ($env:OS -eq 'Windows_NT' -and [Environment]::Is64BitOperatingSystem) {
        $processors = @(Get-CimInstance Win32_Processor -ErrorAction Stop)
        if ($processors.Count -and $processors.Architecture -contains 12) {
            # Windows 11 on ARM can run the same x64 installer.
            $build = [int] (Get-CimInstance Win32_OperatingSystem -ErrorAction Stop).BuildNumber
            if ($build -ge 22000) { $supportedArchitectures += 12 }
        }
    }
} catch { $processors = @() }
if (!$processors.Count -or @($processors | Where-Object { $_.Architecture -notin $supportedArchitectures }).Count) {
    'result=unsupported'
    'No Context Raven desktop installer is available for this platform.'
    'https://www.contextraven.com/download'
    exit 1
}

$work = $null
$reason = 'host'
$signatureStatus = $null
try {
    $manifestUrl = $env:CONTEXT_RAVEN_MANIFEST_URL
    if (!$manifestUrl) { $manifestUrl = $downloadRoot + 'downloads.json' }
    if (!(Test-RavenDownloadUrl $manifestUrl)) { throw 'Unexpected manifest URL.' }
    $reason = 'setup'
    $work = Join-Path ([IO.Path]::GetTempPath()) "context-raven-install-$([Guid]::NewGuid())"
    [void] [IO.Directory]::CreateDirectory($work)
    $manifestPath = Join-Path $work 'downloads.json'
    $reason = 'download'
    Save-RavenDownload $manifestUrl $manifestPath 65536

    $reason = 'manifest'
    $manifest = Get-Content -LiteralPath $manifestPath -Raw -Encoding UTF8 -ErrorAction Stop |
        ConvertFrom-Json -ErrorAction Stop
    $artifact = $manifest.platforms.'windows-x86_64'
    if ($artifact.url -isnot [string] -or $artifact.url -notmatch '\A[^\s\p{Cc}]+\z' -or
        $artifact.sha256 -isnot [string] -or $artifact.sha256 -notmatch '\A[0-9a-f]{64}\z' -or
        ($artifact.size -isnot [int] -and $artifact.size -isnot [long]) -or $artifact.size -le 0 -or
        $artifact.version -isnot [string] -or $artifact.version -cnotmatch '\A[0-9]+\.[0-9]+\.[0-9]+([-+][A-Za-z0-9.+-]+)?\z') {
        throw 'Missing or invalid installer field.'
    }
    $reason = 'host'
    if (!(Test-RavenDownloadUrl $artifact.url)) { throw 'Unexpected installer URL.' }
    $reason = 'download'
    $installer = Join-Path $work 'setup.exe'
    Save-RavenDownload $artifact.url $installer $artifact.size

    $reason = 'size'
    if ((Get-Item -LiteralPath $installer -ErrorAction Stop).Length -ne $artifact.size) { throw 'Incorrect size.' }
    $reason = 'checksum'
    if ((Get-FileHash -LiteralPath $installer -Algorithm SHA256 -ErrorAction Stop).Hash -ine $artifact.sha256) {
        throw 'Incorrect checksum.'
    }
    $reason = 'signature'
    $authenticode = Get-AuthenticodeSignature -LiteralPath $installer -ErrorAction Stop
    $signatureStatus = $authenticode.Status
    if ($signatureStatus -ne 'Valid' -or !(Test-RavenPublisher $authenticode.SignerCertificate)) {
        throw 'Expected a valid Authenticode signature from Netmark s. r. o.'
    }

    $reason = 'installer'
    $process = Start-Process -FilePath $installer -PassThru -ErrorAction Stop
    # Keep the process handle so Windows PowerShell can read the exit code after the wait.
    $null = $process.Handle
    # The Finish page can launch Context Raven as a child process.
    $process.WaitForExit()
    if ($null -eq $process.ExitCode -or $process.ExitCode -ne 0) { throw 'The installer did not complete successfully.' }
    Set-RavenAppMarker Write
    "result=installed version=$($artifact.version)"
    "signature=$signatureStatus"
} catch {
    "result=refused reason=$reason"
    if ($null -ne $signatureStatus) { "signature=$signatureStatus" }
    exit 1
} finally {
    # Setup's image stays locked for a moment after it exits (mapping, antivirus scan): retry for
    # up to 10 s, or each attempt leaves the 18 MB installer in %TEMP% (measured on Windows 11).
    for ($attempt = 0; $work -and $attempt -lt 20 -and (Test-Path -LiteralPath $work); $attempt++) {
        Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
        if (Test-Path -LiteralPath $work) { Start-Sleep -Milliseconds 500 }
    }
}
exit 0
