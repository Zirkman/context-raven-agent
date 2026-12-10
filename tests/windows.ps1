param([string] $Endpoint, [string] $RequestLog)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$scripts = Join-Path $PSScriptRoot '../plugins/context-raven/skills/context-raven/scripts'
foreach ($file in Get-ChildItem -LiteralPath $scripts -Filter '*.ps1') {
    $tokens = $null
    $errors = $null
    [void] [Management.Automation.Language.Parser]::ParseFile($file.FullName, [ref] $tokens, [ref] $errors)
    if ($errors.Count) { throw "FAIL powershell-syntax: $errors" }
}
'PASS PowerShell script syntax'
$hookFile = Join-Path $scripts '../../../hooks/hooks.json'
$hook = (Get-Content -LiteralPath $hookFile -Raw | ConvertFrom-Json).hooks.SessionStart[0].hooks[0]
$hookOutput = @(& ([scriptblock]::Create($hook.command)) 2>&1)
if ($hookOutput.Count) { throw 'FAIL Claude SessionStart must be silent in PowerShell' }
'PASS Claude hook is silent in PowerShell'
if ($env:OS -ne 'Windows_NT') {
    'SKIP PowerShell Windows runtime (requires Windows)'
    exit 0
}

$fixtureState = @{}

function Assert-Equal ($Label, $Expected, $Actual) {
    if ($Actual -cne $Expected) { throw "FAIL ${Label}: expected <$Expected>, got <$Actual>" }
}

# Report only the local test registry state and capture the process handoff.
function Test-Path {
    param([string] $LiteralPath, [string] $PathType = 'Any', [string] $ErrorAction = 'Stop')
    if ($LiteralPath -like '*contextraven') { return $fixtureState.installed }
    Microsoft.PowerShell.Management\Test-Path -LiteralPath $LiteralPath -PathType $PathType -ErrorAction $ErrorAction
}
function Get-Item {
    param([string] $LiteralPath, [switch] $Force, [string] $ErrorAction = 'Stop')
    if ($LiteralPath -like '*contextraven\shell\open\command') {
        $command = [pscustomobject] @{ Executable = $fixtureState.testExe }
        $command | Add-Member ScriptMethod GetValue { '"' + $this.Executable + '" "%1"' }
        return $command
    }
    Microsoft.PowerShell.Management\Get-Item -LiteralPath $LiteralPath -Force:$Force -ErrorAction $ErrorAction
}
function Start-Process {
    param([string] $FilePath, [string] $ArgumentList, [switch] $PassThru, [switch] $Wait, [string] $ErrorAction)
    if ($FilePath -clike 'contextraven://watch?path=*') {
        $watch = @{ Url = $FilePath; Body = $null; RequestFile = $null; OpenedAt = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds() }
        if ($FilePath -cmatch '&request=([a-f0-9-]+)$') {
            $id = $Matches[1]
            $dataDir = if ($env:CONTEXT_RAVEN_MIRROR) {
                [IO.Path]::GetDirectoryName($env:CONTEXT_RAVEN_MIRROR)
            } else {
                Join-Path $env:APPDATA 'com.contextraven.desktop'
            }
            $watch.RequestFile = Join-Path $dataDir "watch-requests/$id.json"
            if ([IO.File]::Exists($watch.RequestFile)) {
                $watch.Body = [IO.File]::ReadAllText($watch.RequestFile)
            }
        }
        $fixtureState.watch = $watch
    }
    if ($fixtureState.handoffFails) { throw 'Fixture handoff failure.' }
    $fixtureState.handoffs.Add(@{ FilePath = $FilePath; ArgumentList = $ArgumentList })
    if ($PassThru) {
        $fixtureState.installerHash = (Get-FileHash -LiteralPath $FilePath -Algorithm SHA256).Hash
        $fixtureState.installerProcess = [pscustomobject] @{
            FixtureExit = $fixtureState.installerExit; Waited = $false; HandleRead = $false; WaitedForTree = $Wait.IsPresent
        }
        $fixtureState.installerProcess | Add-Member ScriptProperty Handle {
            $this.HandleRead = !$this.Waited
            [IntPtr] 1
        }
        $fixtureState.installerProcess | Add-Member ScriptProperty ExitCode {
            if ($this.HandleRead -and $this.Waited) { $this.FixtureExit }
        }
        $fixtureState.installerProcess | Add-Member ScriptMethod WaitForExit { $this.Waited = $true }
        return $fixtureState.installerProcess
    }
}
function Get-CimInstance {
    param([string] $ClassName, [string] $ErrorAction = 'Stop')
    if ($ClassName -eq 'Win32_Processor') { return [pscustomobject] @{ Architecture = $fixtureState.processor } }
    if ($ClassName -eq 'Win32_OperatingSystem' -and $null -ne $fixtureState.osBuild) {
        return [pscustomobject] @{ BuildNumber = $fixtureState.osBuild }
    }
    CimCmdlets\Get-CimInstance -ClassName $ClassName -ErrorAction $ErrorAction
}
function Get-AuthenticodeSignature {
    param([string] $LiteralPath, [string] $ErrorAction)
    $fixtureState.signatureChecks++
    $certificate = $null
    if ($fixtureState.signerSubject) {
        $certificate = [pscustomobject] @{ Subject = $fixtureState.signerSubject; SimpleName = $fixtureState.signerName }
        $certificate | Add-Member ScriptMethod GetNameInfo {
            param($NameType, $ForIssuer)
            if ($NameType -ceq 'SimpleName' -and !$ForIssuer) { $this.SimpleName }
        }
    }
    [pscustomobject] @{ Status = $fixtureState.signature; SignerCertificate = $certificate }
}
function curl.exe {
    $url = $args[-1]
    if ($url -clike 'file:///*' -or $url -clike 'http://127.0.0.1:*/stop') {
        & $fixtureState.realCurl @args
        return
    }
    $fixtureState.downloadAttempts++
    $fixtureState.downloadArguments.Add($args)
    $source = switch -CaseSensitive ($url) {
        'https://downloads.contextraven.com/desktop/downloads.json' { $fixtureState.manifestPath }
        'https://downloads.contextraven.com/desktop/setup.exe' { $fixtureState.installerFixture }
        default { throw 'Unexpected installer fixture URL.' }
    }
    $output = [Array]::IndexOf($args, '--output')
    if ($output -lt 0) { throw 'Missing installer output path.' }
    [IO.File]::Copy($source, $args[$output + 1])
    $global:LASTEXITCODE = $fixtureState.curlFixtureExit
    $fixtureState.curlFixtureStatus
}
function Assert-InstallerCurlOptions ($Arguments, [long] $Limit, [string] $Url) {
    $destination = [Array]::IndexOf($Arguments, '--output') + 1
    $Arguments[$destination] = '<destination>'
    $expected = @('-q', '--fail', '--silent', '--globoff', '--proto', '=https',
        '--connect-timeout', '10', '--max-time', '120', '--max-filesize', [string] $Limit,
        '--output', '<destination>', '--write-out', '%{http_code}', '--', $Url)
    Assert-Equal windows-install-download-options ($expected -join '|') ($Arguments -join '|')
}
function Assert-InstallRefusal ($Label, $Reason, $ExitCode, $Output, $Handoffs, $SignatureChecks, $Downloads) {
    Assert-Equal $Label $Reason $Output[0]
    Assert-Equal "$Label-exit" 1 $ExitCode
    Assert-Equal "$Label-handoffs" $Handoffs $fixtureState.handoffs.Count
    Assert-Equal "$Label-signature-checks" $SignatureChecks $fixtureState.signatureChecks
    Assert-Equal "$Label-network-downloads" $Downloads $fixtureState.downloadAttempts
    Assert-Equal "$Label-marker" $false ([IO.File]::Exists($marker))
}

function Get-ExpectedWatchUrl ([string] $Path) {
    'contextraven://watch?path=' + [regex]::Replace($Path, '[^A-Za-z0-9._~-]+', {
        param($Match)
        ([Text.Encoding]::UTF8.GetBytes($Match.Value) | ForEach-Object { '%{0:X2}' -f $_ }) -join ''
    })
}

function Assert-WatchRequest ([string] $Path, [long] $StartedAt) {
    $watch = $fixtureState.watch
    if ($watch.Url -cnotmatch '&request=([a-f0-9]{8}-[a-f0-9]{4}-4[a-f0-9]{3}-[89ab][a-f0-9]{3}-[a-f0-9]{12})$') {
        throw 'FAIL windows-watch-request-id: opener did not get a lowercase UUIDv4'
    }
    Assert-Equal windows-watch-request-url ((Get-ExpectedWatchUrl $Path) + '&request=' + $Matches[1]) $watch.Url
    if ($null -eq $watch.Body) { throw 'FAIL windows-watch-request-before-open: matching request file missing at opener entry' }
    try { $request = $watch.Body | ConvertFrom-Json -ErrorAction Stop }
    catch { throw 'FAIL windows-watch-request-json: invalid JSON' }
    Assert-Equal windows-watch-request-json $Path $request.path
    if ($request.createdAt -isnot [long] -or $request.createdAt -lt $StartedAt -or $request.createdAt -gt $watch.OpenedAt) {
        throw 'FAIL windows-watch-request-timestamp: expected Unix milliseconds within the handoff window'
    }
}

function Invoke-Feedback {
    # API responses can omit message. Exercise the script with PowerShell's normal property access.
    Set-StrictMode -Off
    & "$scripts/feedback.ps1" @args
}

$work = Join-Path ([IO.Path]::GetTempPath()) "context-raven-windows-$([Guid]::NewGuid())"
$previousMirror = $env:CONTEXT_RAVEN_MIRROR
$previousAppData = $env:APPDATA
$previousManifest = $env:CONTEXT_RAVEN_MANIFEST_URL
$previousTest = $env:CONTEXT_RAVEN_TEST
$ownServer = $false
$link = $null
[void] [IO.Directory]::CreateDirectory($work)
try {
    $python = Get-Command python.exe -CommandType Application -All -ErrorAction SilentlyContinue |
        Where-Object { $_.Source -notlike '*\WindowsApps\*' } |
        Select-Object -First 1 -ExpandProperty Source
    if (!$python) { throw 'FAIL Windows tests require python.exe outside WindowsApps.' }
    $fixtureState.realCurl = Get-Command curl.exe -CommandType Application -ErrorAction Stop |
        Select-Object -First 1 -ExpandProperty Source
    if (!$Endpoint) {
        $server = Join-Path $PSScriptRoot 'fixtures/feedback_server.py'
        $ready = Join-Path $work 'port'
        $RequestLog = Join-Path $work 'requests'
        $serverArgs = '"{0}" "{1}" "{2}"' -f $server, $ready, $RequestLog
        # Hidden: a visible console window pops up on the owner's desktop for every run.
        $child = Microsoft.PowerShell.Management\Start-Process -FilePath $python -ArgumentList $serverArgs -PassThru -WindowStyle Hidden
        # Owned from the moment it exists, so cleanup stops it even if the port read below fails.
        $ownServer = $true
        for ($i = 0; $i -lt 50 -and !(Test-Path -LiteralPath $ready); $i++) {
            if ($child.HasExited) { throw 'FAIL Windows loopback server exited before binding.' }
            Start-Sleep -Milliseconds 100
        }
        $Endpoint = 'http://127.0.0.1:' + [IO.File]::ReadAllText($ready)
    }

    $fixtureState.installed = $true
    $fixtureState.handoffFails = $false
    $fixtureState.processor = 9
    $fixtureState.osBuild = $null
    $fixtureState.signature = 'NotSigned'
    $fixtureState.signerSubject = $null
    $fixtureState.signerName = $null
    $fixtureState.signatureChecks = 0
    $fixtureState.downloadAttempts = 0
    $fixtureState.downloadArguments = [Collections.Generic.List[object]]::new()
    $fixtureState.curlFixtureStatus = '200'
    $fixtureState.curlFixtureExit = 0
    $fixtureState.installerExit = 0
    $fixtureState.installerProcess = $null
    $env:APPDATA = Join-Path $work 'appdata'
    $marker = Join-Path $env:APPDATA 'context-raven-agent/app-installed'
    $declineCommands = @{}
    foreach ($row in Get-Content -LiteralPath (Join-Path $scripts '../SKILL.md')) {
        if ($row -cmatch '^\| (Set decline marker path|Check for a decline|Record a decline|Clear a decline) \|') {
            $label = $Matches[1]
            $cells = [regex]::Matches($row, '`([^`]+)`')
            $declineCommands[$label] = [scriptblock]::Create($cells[1].Groups[1].Value)
        }
    }
    . $declineCommands['Set decline marker path']
    $declinePath = Join-Path $env:APPDATA 'context-raven-agent/install-declined'
    Assert-Equal windows-install-decline-initial $false (& $declineCommands['Check for a decline'])
    & $declineCommands['Record a decline']
    Assert-Equal windows-install-decline-write $true ([IO.File]::Exists($declinePath))
    Assert-Equal windows-install-decline-persistent $true (& $declineCommands['Check for a decline'])
    & $declineCommands['Clear a decline']
    Assert-Equal windows-install-decline-clear $false ([IO.File]::Exists($declinePath))
    $fixtureState.testExe = Join-Path $work 'registered Context Raven.exe'
    [IO.File]::WriteAllText($fixtureState.testExe, 'registered application fixture')
    $fixtureState.handoffs = [Collections.Generic.List[object]]::new()
    $watched = (New-Item -ItemType Directory -Path "$work/a/b" -Force).FullName
    $inside = (New-Item -ItemType Directory -Path "$watched/child").FullName
    $sibling = (New-Item -ItemType Directory -Path "$work/a/bc").FullName
    $link = (New-Item -ItemType Junction -Path "$work/shortcut" -Target $watched).FullName
    $env:CONTEXT_RAVEN_MIRROR = Join-Path $work 'mirror.json'
    $mirror = @{ version = 1; updatedAt = '2026-12-06T00:00:00Z'; folders = @(@{ name = 'b'; path = $watched }) }
    $mirror | ConvertTo-Json -Compress -Depth 4 | Set-Content -LiteralPath $env:CONTEXT_RAVEN_MIRROR -Encoding UTF8

    foreach ($script in Get-ChildItem -LiteralPath $scripts -Filter '*.ps1') {
        $output = & $script.FullName --help
        if ($LASTEXITCODE -ne 0 -or $output -notlike 'Usage:*') { throw "FAIL Windows help $($script.Name)" }
    }
    Assert-Equal status-watched "status=watched root=$watched" ((& "$scripts/status.ps1" $watched.ToUpperInvariant())[0])
    Assert-Equal windows-status-marker-write $true ([IO.File]::Exists($marker))
    Assert-Equal status-inside "status=inside root=$watched" ((& "$scripts/status.ps1" $inside)[0])
    Assert-Equal status-sibling 'status=not-watched root=' ((& "$scripts/status.ps1" $sibling)[0])
    Assert-Equal status-junction "status=watched root=$watched" ((& "$scripts/status.ps1" $link)[0])
    $savedMirror = $env:CONTEXT_RAVEN_MIRROR
    $env:CONTEXT_RAVEN_MIRROR = Join-Path $work 'absent'
    Assert-Equal status-unknown 'status=unknown root=' ((& "$scripts/status.ps1" $watched)[0])
    $env:CONTEXT_RAVEN_MIRROR = $savedMirror
    [IO.File]::SetLastWriteTimeUtc($marker, [datetime] '2000-01-01')
    $markerTime = [IO.File]::GetLastWriteTimeUtc($marker)
    Assert-Equal windows-status-uses-marker "status=watched root=$watched" ((& "$scripts/status.ps1" --cached $watched)[0])
    Assert-Equal windows-status-uses-marker-mtime $markerTime ([IO.File]::GetLastWriteTimeUtc($marker))
    $fixtureState.installed = $false
    Assert-Equal windows-status-stale-marker 'status=app-missing root=' ((& "$scripts/status.ps1" --cached $watched)[0])
    Assert-Equal windows-status-stale-marker-removal $false ([IO.File]::Exists($marker))
    Assert-Equal status-app-missing 'status=app-missing root=' ((& "$scripts/status.ps1" $watched)[0])
    $fixtureState.installed = $true
    & "$scripts/status.ps1" $watched | Out-Null
    [IO.File]::Delete($fixtureState.testExe)
    Assert-Equal windows-status-orphaned-protocol 'status=app-missing root=' ((& "$scripts/status.ps1" --cached $watched)[0])
    Assert-Equal windows-status-orphaned-protocol-removal $false ([IO.File]::Exists($marker))
    [IO.File]::WriteAllText($fixtureState.testExe, 'registered application fixture')

    $special = (New-Item -ItemType Directory -Path (Join-Path $work (([char]0xDA).ToString() + ([char]0x10D).ToString() + "ty 2026 #&%+ '"))).FullName
    $url = Get-ExpectedWatchUrl $special
    Assert-Equal watch-url $url (& "$scripts/watch.ps1" --print-url $special)
    Assert-Equal watch-covered 'This folder is watched.' (& "$scripts/watch.ps1" --print-url $watched)
    Assert-Equal watch-reveal (Get-ExpectedWatchUrl $watched) (& "$scripts/watch.ps1" --print-url --reveal $watched)
    Assert-Equal watch-preview-only 0 $fixtureState.handoffs.Count
    $requests = Join-Path $work 'watch-requests'
    Assert-Equal windows-watch-preview-request $false ([IO.Directory]::Exists($requests))
    foreach ($refused in @([IO.Path]::GetPathRoot($work), $HOME, "$work/missing")) {
        & "$scripts/watch.ps1" $refused | Out-Null
        Assert-Equal watch-refused 2 $LASTEXITCODE
    }
    Assert-Equal windows-watch-refused-request $false ([IO.Directory]::Exists($requests))
    Assert-Equal windows-watch-refused-handoffs 0 $fixtureState.handoffs.Count
    $startedAt = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
    & "$scripts/watch.ps1" $special | Out-Null
    Assert-WatchRequest $special $startedAt
    Assert-Equal windows-watch-request-only-file 1 ([IO.Directory]::GetFileSystemEntries($requests)).Length

    $file = (New-Item -ItemType File -Path "$work/test note.md").FullName
    & "$scripts/open.ps1" $file
    Assert-Equal open-executable $fixtureState.testExe $fixtureState.handoffs[1].FilePath
    Assert-Equal open-argument ('"{0}"' -f $file) $fixtureState.handoffs[1].ArgumentList
    & "$scripts/open.ps1" "$work/no.md"
    Assert-Equal open-missing 2 $LASTEXITCODE
    Assert-Equal open-only-two-handoffs 2 $fixtureState.handoffs.Count

    $defaultData = Join-Path $env:APPDATA 'com.contextraven.desktop'
    [void] [IO.Directory]::CreateDirectory($defaultData)
    [IO.File]::Copy($savedMirror, (Join-Path $defaultData 'watched-folders.json'))
    $env:CONTEXT_RAVEN_MIRROR = ''
    $defaultRequests = Join-Path $defaultData 'watch-requests'
    $handoffs = $fixtureState.handoffs.Count
    & "$scripts/watch.ps1" $watched | Out-Null
    & "$scripts/watch.ps1" $inside | Out-Null
    Assert-Equal windows-watch-covered-handoffs $handoffs $fixtureState.handoffs.Count
    Assert-Equal windows-watch-covered-requests $false ([IO.Directory]::Exists($defaultRequests))
    foreach ($covered in @(
        @{ Status = 'watched'; InputPath = $link; Path = $watched }
        @{ Status = 'inside'; InputPath = (Join-Path $link 'child'); Path = $inside }
    )) {
        $handoffs = $fixtureState.handoffs.Count
        & "$scripts/watch.ps1" --reveal $covered.InputPath | Out-Null
        $label = 'windows-watch-reveal-' + $covered.Status
        Assert-Equal "$label-handoff" ($handoffs + 1) $fixtureState.handoffs.Count
        Assert-Equal $label (Get-ExpectedWatchUrl $covered.Path) $fixtureState.watch.Url
        Assert-Equal "$label-request" $false ([IO.Directory]::Exists($defaultRequests))
    }
    & "$scripts/watch.ps1" $special | Out-Null
    Assert-WatchRequest $special $startedAt

    $blocked = Join-Path $work 'blocked'
    [void] [IO.Directory]::CreateDirectory($blocked)
    $blockedRequests = Join-Path $blocked 'watch-requests'
    [IO.File]::WriteAllText($blockedRequests, 'blocks directory creation')
    $env:CONTEXT_RAVEN_MIRROR = Join-Path $blocked 'mirror.json'
    $handoffs = $fixtureState.handoffs.Count
    & "$scripts/watch.ps1" $special | Out-Null
    Assert-Equal windows-watch-write-failure-handoffs ($handoffs + 1) $fixtureState.handoffs.Count
    Assert-Equal windows-watch-write-failure $url $fixtureState.watch.Url

    $missingData = Join-Path $work 'missing-app'
    $env:CONTEXT_RAVEN_MIRROR = Join-Path $missingData 'mirror.json'
    $fixtureState.installed = $false
    $handoffs = $fixtureState.handoffs.Count
    & "$scripts/watch.ps1" $special | Out-Null
    Assert-Equal windows-watch-app-missing-handoffs ($handoffs + 1) $fixtureState.handoffs.Count
    Assert-Equal windows-watch-app-missing $url $fixtureState.watch.Url
    Assert-Equal windows-watch-app-missing-request $false ([IO.Directory]::Exists($missingData))
    $fixtureState.installed = $true
    $env:CONTEXT_RAVEN_MIRROR = $savedMirror

    & "$scripts/status.ps1" $watched | Out-Null
    $fixtureState.handoffFails = $true
    & "$scripts/open.ps1" $file
    Assert-Equal windows-open-failed-handoff 1 $LASTEXITCODE
    Assert-Equal windows-open-marker-remove $false ([IO.File]::Exists($marker))
    & "$scripts/status.ps1" $watched | Out-Null
    & "$scripts/watch.ps1" $special | Out-Null
    Assert-Equal windows-watch-failed-handoff 1 $LASTEXITCODE
    Assert-Equal windows-watch-marker-remove $false ([IO.File]::Exists($marker))
    Assert-WatchRequest $special $startedAt
    Assert-Equal windows-watch-failed-handoff-request $false ([IO.File]::Exists($fixtureState.watch.RequestFile))
    $fixtureState.handoffFails = $false

    $fixture = Join-Path $work 'fixture.exe'
    [IO.File]::WriteAllText($fixture, 'installer fixture')
    $fixtureState.installerFixture = $fixture
    $fixtureState.manifestPath = Join-Path $work 'downloads.json'
    $env:CONTEXT_RAVEN_MANIFEST_URL = ([uri] $fixtureState.manifestPath).AbsoluteUri
    $env:CONTEXT_RAVEN_TEST = '1'
    $size = (Get-Item -LiteralPath $fixture).Length
    $hash = (Get-FileHash -LiteralPath $fixture -Algorithm SHA256).Hash
    $artifact = @{ url = ([uri] $fixture).AbsoluteUri; size = $size; sha256 = $hash; version = '0.1.13' }
    function Write-InstallFixture ($Entry) {
        @{ version = '0.1.13'; platforms = @{ 'windows-x86_64' = $Entry } } |
            ConvertTo-Json -Depth 4 | Set-Content -LiteralPath $fixtureState.manifestPath -Encoding UTF8
    }
    Write-InstallFixture $artifact
    $output = @(& "$scripts/install.ps1")
    Assert-InstallRefusal windows-install-consent 'result=refused reason=consent' $LASTEXITCODE $output 2 0 0
    $env:CONTEXT_RAVEN_TEST = $null
    $output = @(& "$scripts/install.ps1" --yes)
    Assert-InstallRefusal windows-install-local-manifest 'result=refused reason=host' $LASTEXITCODE $output 2 0 0
    $env:CONTEXT_RAVEN_MANIFEST_URL = 'https://downloads.contextraven.com/desktop/downloads.json'
    $output = @(& "$scripts/install.ps1" --yes)
    Assert-InstallRefusal windows-install-local-artifact 'result=refused reason=host' $LASTEXITCODE $output 2 0 1
    $fixtureState.downloadAttempts = 0
    $env:CONTEXT_RAVEN_MANIFEST_URL = ([uri] $fixtureState.manifestPath).AbsoluteUri
    $env:CONTEXT_RAVEN_TEST = '1'

    [IO.File]::AppendAllText($fixtureState.manifestPath, (' ' * 65536))
    $output = @(& "$scripts/install.ps1" --yes)
    Assert-InstallRefusal windows-install-manifest-limit 'result=refused reason=download' $LASTEXITCODE $output 2 0 0
    foreach ($case in @('checksum', 'size', 'oversized', 'lookalike', 'embedded', 'traversal', 'missing', 'wrong-type')) {
        $entry = $artifact.Clone()
        $reason = $case
        switch ($case) {
            'checksum' { $entry.sha256 = '0' * 64 }
            'size' { $entry.size++ }
            'oversized' { $reason = 'download'; $entry.size-- }
            'lookalike' { $reason = 'host'; $entry.url = 'https://downloads.contextraven.com.evil/desktop/setup.exe' }
            'embedded' { $reason = 'host'; $entry.url = 'https://evil.invalid/?https://downloads.contextraven.com/desktop/setup.exe' }
            'traversal' { $reason = 'host'; $entry.url = 'https://downloads.contextraven.com/desktop/../setup.exe' }
            'missing' { $reason = 'manifest'; $entry.Remove('version') }
            'wrong-type' { $reason = 'manifest'; $entry.size = [string] $size }
        }
        Write-InstallFixture $entry
        $output = @(& "$scripts/install.ps1" --yes)
        Assert-InstallRefusal "windows-install-$case" "result=refused reason=$reason" $LASTEXITCODE $output 2 0 0
    }
    Write-InstallFixture $artifact
    $netmark = 'Netmark s. r. o.'
    $netmarkSubject = 'CN=Netmark s. r. o., O=Netmark s. r. o., C=SK'
    $fixtureState.signature = 'HashMismatch'
    $fixtureState.signerSubject = $netmarkSubject
    $fixtureState.signerName = $netmark
    $output = @(& "$scripts/install.ps1" --yes)
    Assert-InstallRefusal windows-install-bad-signature 'result=refused reason=signature' $LASTEXITCODE $output 2 1 0
    Assert-Equal windows-install-signature-detail 'signature=HashMismatch' $output[1]
    $fixtureState.signature = 'NotSigned'
    $fixtureState.signerSubject = $null
    $output = @(& "$scripts/install.ps1" --yes)
    Assert-InstallRefusal windows-install-unsigned 'result=refused reason=signature' $LASTEXITCODE $output 2 2 0
    $fixtureState.signature = 'Valid'
    $expectedSignatureChecks = 2
    $invalidPublishers = @(
        @{ Case = 'other-publisher'; Name = 'Other Publisher'; Subject = 'CN=Other Publisher, O=Other Publisher, C=US' }
        @{ Case = 'lookalike-publisher'; Name = 'Netmark s. r. o. Trading'; Subject = 'CN=Netmark s. r. o. Trading, O=Netmark s. r. o., C=SK' }
        @{ Case = 'wrong-country'; Name = $netmark; Subject = 'CN=Netmark s. r. o., O=Netmark s. r. o., C=CZ' }
        @{ Case = 'wrong-organization'; Name = $netmark; Subject = 'CN=Netmark s. r. o., O=Netmark s. r. o. Trading, C=SK' }
        @{ Case = 'quoted-organization'; Name = $netmark; Subject = 'CN=Netmark s. r. o., OU="Division, O=Netmark s. r. o., Region", C=SK' }
        @{ Case = 'missing-cn'; Name = $netmark; Subject = 'O=Netmark s. r. o., C=SK' }
        @{ Case = 'wrong-simple-name'; Name = 'Other Publisher'; Subject = $netmarkSubject }
    )
    foreach ($publisher in $invalidPublishers) {
        $fixtureState.signerSubject = $publisher.Subject
        $fixtureState.signerName = $publisher.Name
        $expectedSignatureChecks++
        $output = @(& "$scripts/install.ps1" --yes)
        Assert-InstallRefusal "windows-install-$($publisher.Case)" 'result=refused reason=signature' $LASTEXITCODE $output 2 $expectedSignatureChecks 0
    }
    $fixtureState.signerSubject = $netmarkSubject
    $fixtureState.signerName = $netmark
    $output = @(& "$scripts/install.ps1" --yes)
    $exitCode = $LASTEXITCODE
    $expectedSignatureChecks++
    if ($fixtureState.installerProcess) {
        Assert-Equal windows-install-process-handle $true $fixtureState.installerProcess.HandleRead
        Assert-Equal windows-install-waits $true $fixtureState.installerProcess.Waited
        Assert-Equal windows-install-no-tree-wait $false $fixtureState.installerProcess.WaitedForTree
    }
    Assert-Equal windows-install-netmark 'result=installed version=0.1.13' $output[0]
    Assert-Equal windows-install-success-exit 0 $exitCode
    Assert-Equal windows-install-valid-detail 'signature=Valid' $output[1]
    Assert-Equal windows-install-marker-write $true ([IO.File]::Exists($marker))
    Assert-Equal windows-install-launch-hash $hash $fixtureState.installerHash
    Assert-Equal windows-install-netmark-handoffs 3 $fixtureState.handoffs.Count
    Assert-Equal windows-install-netmark-signature-checks $expectedSignatureChecks $fixtureState.signatureChecks

    Remove-Item -LiteralPath $marker
    $fixtureState.installerExit = 2
    $output = @(& "$scripts/install.ps1" --yes)
    $expectedSignatureChecks++
    Assert-InstallRefusal windows-install-process-exit 'result=refused reason=installer' $LASTEXITCODE $output 4 $expectedSignatureChecks 0

    $fixtureState.installerExit = 0
    $trustedManifest = 'https://downloads.contextraven.com/desktop/downloads.json'
    $trustedInstaller = 'https://downloads.contextraven.com/desktop/setup.exe'
    $env:CONTEXT_RAVEN_MANIFEST_URL = $trustedManifest
    $entry = $artifact.Clone()
    $entry.url = $trustedInstaller
    Write-InstallFixture $entry
    $fixtureState.curlFixtureStatus = '302'
    $output = @(& "$scripts/install.ps1" --yes)
    Assert-InstallRefusal windows-install-download-redirect 'result=refused reason=download' $LASTEXITCODE $output 4 $expectedSignatureChecks 1
    $fixtureState.curlFixtureStatus = '200'
    $fixtureState.curlFixtureExit = 63
    $output = @(& "$scripts/install.ps1" --yes)
    Assert-InstallRefusal windows-install-download-curl-exit 'result=refused reason=download' $LASTEXITCODE $output 4 $expectedSignatureChecks 2
    $fixtureState.curlFixtureExit = 0
    $fixtureState.signerSubject = 'CN=Netmark s. r. o., O=Netmark s. r. o.'
    $fixtureState.downloadArguments.Clear()
    $output = @(& "$scripts/install.ps1" --yes)
    $exitCode = $LASTEXITCODE
    Assert-Equal windows-install-optional-country 'result=installed version=0.1.13' $output[0]
    Assert-Equal windows-install-optional-country-exit 0 $exitCode
    Assert-Equal windows-install-download-count 2 $fixtureState.downloadArguments.Count
    Assert-InstallerCurlOptions $fixtureState.downloadArguments[0] 65536 $trustedManifest
    Assert-InstallerCurlOptions $fixtureState.downloadArguments[1] $size $trustedInstaller

    Remove-Item -LiteralPath $marker
    $handoffs = $fixtureState.handoffs.Count
    $signatureChecks = $fixtureState.signatureChecks
    $downloads = $fixtureState.downloadAttempts
    $fixtureState.processor = 12
    $fixtureState.osBuild = '19045'
    $output = @(& "$scripts/install.ps1" --yes)
    Assert-InstallRefusal windows-install-arm64-windows10 'result=unsupported' $LASTEXITCODE $output $handoffs $signatureChecks $downloads
    Assert-Equal windows-install-arm64-windows10-link 'https://www.contextraven.com/download' $output[-1]

    $fixtureState.processor = 0
    $fixtureState.osBuild = '22631'
    $output = @(& "$scripts/install.ps1" --yes)
    Assert-InstallRefusal windows-install-x86 'result=unsupported' $LASTEXITCODE $output $handoffs $signatureChecks $downloads

    $fixtureState.processor = 12
    $fixtureState.downloadArguments.Clear()
    $output = @(& "$scripts/install.ps1" --yes)
    $exitCode = $LASTEXITCODE
    Assert-Equal windows-install-arm64-windows11 'result=installed version=0.1.13' $output[0]
    Assert-Equal windows-install-arm64-windows11-exit 0 $exitCode
    Assert-Equal windows-install-arm64-windows11-download-count 2 $fixtureState.downloadArguments.Count
    Assert-InstallerCurlOptions $fixtureState.downloadArguments[0] 65536 $trustedManifest
    Assert-InstallerCurlOptions $fixtureState.downloadArguments[1] $size $trustedInstaller
    $fixtureState.osBuild = $null

    $fixtureState.installed = $false
    $email = 'tester@example.invalid'
    $message = '@' + $file
    $image = Join-Path $work 'image ,; name.png'
    [IO.File]::WriteAllBytes($image, [byte[]] (137, 80, 78, 71, 13, 10, 26, 10))
    $preview = Invoke-Feedback --message $message --email $email --image $image --endpoint "$Endpoint/windows-preview/200"
    Assert-Equal feedback-preview-exit 3 $LASTEXITCODE
    if ($preview -cnotcontains $message -or $preview -cnotcontains 'Version: not installed') {
        throw 'FAIL Windows feedback preview literal message and version'
    }
    $response = Invoke-Feedback --yes --message $message --email $email --image $image --endpoint "$Endpoint/windows-send/200"
    Assert-Equal feedback-send 0 $LASTEXITCODE
    Assert-Equal feedback-http 'HTTP 200' $response[0]
    $response = Invoke-Feedback --yes --message $message --email $email --endpoint "$Endpoint/windows-rate/429"
    Assert-Equal feedback-rate-exit 1 $LASTEXITCODE
    if ($response -cnotcontains 'Please try again later.') { throw 'FAIL Windows feedback rate message' }

    $requests = @(Get-Content -LiteralPath $RequestLog | ForEach-Object { ConvertFrom-Json $_ })
    Assert-Equal feedback-preview-count 0 @($requests | Where-Object path -eq '/windows-preview/200').Count
    Assert-Equal feedback-rate-count 1 @($requests | Where-Object path -eq '/windows-rate/429').Count
    $send = @($requests | Where-Object path -eq '/windows-send/200')
    Assert-Equal feedback-send-count 1 $send.Count
    $platform = (Get-CimInstance Win32_OperatingSystem).Caption
    & $python (Join-Path $PSScriptRoot 'fixtures/check_feedback.py') $RequestLog $platform $image $message 'not installed' '/windows-send/200'
    Assert-Equal feedback-fields 0 $LASTEXITCODE
    'PASS PowerShell filesystem, link dispatch, and loopback request checks'
} finally {
    $env:CONTEXT_RAVEN_MIRROR = $previousMirror
    $env:APPDATA = $previousAppData
    $env:CONTEXT_RAVEN_MANIFEST_URL = $previousManifest
    $env:CONTEXT_RAVEN_TEST = $previousTest
    if ($ownServer) {
        if ($Endpoint) { & curl.exe -q --silent --noproxy '*' --max-time 2 "$Endpoint/stop" | Out-Null }
        if (!$child.WaitForExit(3000)) { $child.Kill(); [void] $child.WaitForExit(3000) }
        $child.Dispose()
    }
    if ($link) { [IO.Directory]::Delete($link) }
    [IO.Directory]::Delete($work, $true)
}
