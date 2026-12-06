param([string] $Endpoint, [string] $RequestLog)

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

function Assert-Equal ($Label, $Expected, $Actual) {
    if ($Actual -cne $Expected) { throw "FAIL ${Label}: expected <$Expected>, got <$Actual>" }
}

# Report only the local test registry state and capture the process handoff.
function Test-Path {
    param([string] $LiteralPath, [string] $PathType = 'Any', [string] $ErrorAction = 'Stop')
    if ($LiteralPath -like '*contextraven') { return $script:installed }
    Microsoft.PowerShell.Management\Test-Path -LiteralPath $LiteralPath -PathType $PathType -ErrorAction $ErrorAction
}
function Get-Item {
    param([string] $LiteralPath, [switch] $Force, [string] $ErrorAction = 'Stop')
    if ($LiteralPath -like '*contextraven\shell\open\command') {
        $command = [pscustomobject] @{}
        $command | Add-Member ScriptMethod GetValue { '"' + $script:testExe + '" "%1"' }
        return $command
    }
    Microsoft.PowerShell.Management\Get-Item -LiteralPath $LiteralPath -Force:$Force -ErrorAction $ErrorAction
}
function Start-Process {
    param([string] $FilePath, [string] $ArgumentList, [string] $ErrorAction)
    $script:handoffs.Add(@{ FilePath = $FilePath; ArgumentList = $ArgumentList })
}

$work = Join-Path ([IO.Path]::GetTempPath()) "context-raven-windows-$([Guid]::NewGuid())"
$previousMirror = $env:CONTEXT_RAVEN_MIRROR
$ownServer = $false
[void] [IO.Directory]::CreateDirectory($work)
try {
    if (!$Endpoint) {
        $server = Join-Path $PSScriptRoot 'fixtures/feedback_server.py'
        $ready = Join-Path $work 'port'
        $RequestLog = Join-Path $work 'requests'
        $python = (Get-Command python.exe -CommandType Application).Source
        $serverArgs = '"{0}" "{1}" "{2}"' -f $server, $ready, $RequestLog
        $child = Microsoft.PowerShell.Management\Start-Process -FilePath $python -ArgumentList $serverArgs -PassThru
        for ($i = 0; $i -lt 50 -and !(Test-Path -LiteralPath $ready); $i++) {
            if ($child.HasExited) { throw 'FAIL Windows loopback server exited before binding.' }
            Start-Sleep -Milliseconds 100
        }
        $Endpoint = 'http://127.0.0.1:' + [IO.File]::ReadAllText($ready)
        $ownServer = $true
    }

    $script:installed = $true
    $script:testExe = Join-Path $env:SystemRoot 'System32/notepad.exe'
    $script:handoffs = [Collections.Generic.List[object]]::new()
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
    Assert-Equal status-inside "status=inside root=$watched" ((& "$scripts/status.ps1" $inside)[0])
    Assert-Equal status-sibling 'status=not-watched root=' ((& "$scripts/status.ps1" $sibling)[0])
    Assert-Equal status-junction "status=watched root=$watched" ((& "$scripts/status.ps1" $link)[0])
    $savedMirror = $env:CONTEXT_RAVEN_MIRROR
    $env:CONTEXT_RAVEN_MIRROR = Join-Path $work 'absent'
    Assert-Equal status-unknown 'status=unknown root=' ((& "$scripts/status.ps1" $watched)[0])
    $env:CONTEXT_RAVEN_MIRROR = $savedMirror
    $script:installed = $false
    Assert-Equal status-app-missing 'status=app-missing root=' ((& "$scripts/status.ps1" $watched)[0])
    $script:installed = $true

    $special = (New-Item -ItemType Directory -Path (Join-Path $work (([char]0xDA).ToString() + ([char]0x10D).ToString() + "ty 2026 #&%+ '"))).FullName
    $url = 'contextraven://watch?path=' + [uri]::EscapeDataString($special)
    Assert-Equal watch-url $url (& "$scripts/watch.ps1" --print-url $special)
    Assert-Equal watch-covered 'This folder is watched.' (& "$scripts/watch.ps1" --print-url $watched)
    Assert-Equal watch-reveal ('contextraven://watch?path=' + [uri]::EscapeDataString($watched)) (& "$scripts/watch.ps1" --print-url --reveal $watched)
    Assert-Equal watch-preview-only 0 $script:handoffs.Count
    & "$scripts/watch.ps1" $special | Out-Null
    Assert-Equal watch-handoff $url $script:handoffs[0].FilePath
    foreach ($refused in @([IO.Path]::GetPathRoot($work), $HOME, "$work/missing")) {
        & "$scripts/watch.ps1" --print-url $refused | Out-Null
        Assert-Equal watch-refused 2 $LASTEXITCODE
    }

    $file = (New-Item -ItemType File -Path "$work/test note.md").FullName
    & "$scripts/open.ps1" $file
    Assert-Equal open-executable $script:testExe $script:handoffs[1].FilePath
    Assert-Equal open-argument ('"{0}"' -f $file) $script:handoffs[1].ArgumentList
    & "$scripts/open.ps1" "$work/no.md"
    Assert-Equal open-missing 2 $LASTEXITCODE
    Assert-Equal open-only-two-handoffs 2 $script:handoffs.Count

    $script:installed = $false
    $email = 'tester@example.invalid'
    $message = '@' + $file
    $image = Join-Path $work 'image ,; name.png'
    [IO.File]::WriteAllBytes($image, [byte[]] (137, 80, 78, 71, 13, 10, 26, 10))
    $preview = & "$scripts/feedback.ps1" --message $message --email $email --image $image --endpoint "$Endpoint/windows-preview/200"
    Assert-Equal feedback-preview-exit 3 $LASTEXITCODE
    if ($preview -cnotcontains $message -or $preview -cnotcontains 'Version: not installed') {
        throw 'FAIL Windows feedback preview literal message and version'
    }
    $response = & "$scripts/feedback.ps1" --yes --message $message --email $email --image $image --endpoint "$Endpoint/windows-send/200"
    Assert-Equal feedback-send 0 $LASTEXITCODE
    Assert-Equal feedback-http 'HTTP 200' $response[0]
    $response = & "$scripts/feedback.ps1" --yes --message $message --email $email --endpoint "$Endpoint/windows-rate/429"
    Assert-Equal feedback-rate-exit 1 $LASTEXITCODE
    if ($response -cnotcontains 'Please try again later.') { throw 'FAIL Windows feedback rate message' }

    $requests = @(Get-Content -LiteralPath $RequestLog | ForEach-Object { ConvertFrom-Json $_ })
    Assert-Equal feedback-preview-count 0 @($requests | Where-Object path -eq '/windows-preview/200').Count
    Assert-Equal feedback-rate-count 1 @($requests | Where-Object path -eq '/windows-rate/429').Count
    $send = @($requests | Where-Object path -eq '/windows-send/200')
    Assert-Equal feedback-send-count 1 $send.Count
    $platform = (Get-CimInstance Win32_OperatingSystem).Caption
    $python = (Get-Command python.exe -CommandType Application).Source
    & $python (Join-Path $PSScriptRoot 'fixtures/check_feedback.py') $RequestLog $platform $image $message 'not installed' '/windows-send/200'
    Assert-Equal feedback-fields 0 $LASTEXITCODE
    'PASS PowerShell filesystem, link dispatch, and loopback request checks'
} finally {
    $env:CONTEXT_RAVEN_MIRROR = $previousMirror
    if ($ownServer) {
        & curl.exe -q --silent --noproxy '*' --max-time 2 "$Endpoint/stop" | Out-Null
        [void] $child.WaitForExit(3000)
        $child.Dispose()
    }
    if ($link) { [IO.Directory]::Delete($link) }
    [IO.Directory]::Delete($work, $true)
}
