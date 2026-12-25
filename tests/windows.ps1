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
$sessionStart = (Get-Content -LiteralPath $hookFile -Raw | ConvertFrom-Json).hooks.SessionStart
$hooks = @($sessionStart[0].hooks[0], $sessionStart[1].hooks[0])
$hookOutput = @(& ([scriptblock]::Create($hooks[0].command)) 2>&1)
if ($hookOutput.Count) { throw 'FAIL Claude SessionStart auto-watch must be silent in PowerShell' }
'PASS Claude auto-watch hook is silent in PowerShell'
$hook = $hooks[1]
[void] [scriptblock]::Create($hook.command)
$gitBash = [regex]::Match($hook.command,
    '(?m)^\s*Windows_NT\) powershell\.exe (-NoProfile) (?:-ExecutionPolicy (Bypass) )?(-File) "(\$scripts/status\.ps1)" (--session-start) >/dev/null 2>&1 ;;$')
if (!$gitBash.Success) { throw 'FAIL windows-seen-hook-git-bash command' }
if ($env:OS -ne 'Windows_NT') {
    'SKIP PowerShell Windows runtime (requires Windows)'
    exit 0
}

$fixtureState = @{}

function Assert-Equal ($Label, $Expected, $Actual) {
    if ($Actual -cne $Expected) { throw "FAIL ${Label}: expected <$Expected>, got <$Actual>" }
}

function Assert-OpenPreferencesUpdateRefused ($Label, $Command, $Preferences, $Messages, $ExpectedMessage) {
    $prior = [Convert]::ToBase64String([IO.File]::ReadAllBytes($Preferences))
    $directory = [IO.Path]::GetDirectoryName($Preferences)
    $entries = [IO.Directory]::GetFileSystemEntries($directory).Count
    [void] $Messages.GetStringBuilder().Clear()
    $result = & $Command html off
    Assert-Equal "$Label-exit" 1 $LASTEXITCODE
    Assert-Equal "$Label-no-output" $null $result
    Assert-Equal "$Label-message" ($ExpectedMessage + [Environment]::NewLine) ($Messages.ToString())
    Assert-Equal "$Label-keeps-bytes" $prior ([Convert]::ToBase64String([IO.File]::ReadAllBytes($Preferences)))
    Assert-Equal "$Label-no-stage" $entries ([IO.Directory]::GetFileSystemEntries($directory).Count)
}

function Test-OpenPreferences ($Work) {
    $previous = $env:CONTEXT_RAVEN_MIRROR
    $directory = Join-Path $Work 'preferences config'
    [void] [IO.Directory]::CreateDirectory($directory)
    $mirror = Join-Path $directory 'renamed-mirror.json'
    $preferences = Join-Path $directory 'open-preferences.json'
    $command = Join-Path $scripts 'open-preferences.ps1'
    $allOn = "html on,images on,video-audio on,yaml-json on"
    $imagesOff = $allOn.Replace('images on', 'images off')
    $env:CONTEXT_RAVEN_MIRROR = $mirror
    $previousError = [Console]::Error
    $messages = [IO.StringWriter]::new()
    [Console]::SetError($messages)
    try {
        Assert-Equal windows-preferences-help 'Usage: open-preferences.ps1 [<kind> on|off]' (& $command --help)
        $before = [IO.Directory]::GetFileSystemEntries($directory).Count
        & $command images off
        Assert-Equal windows-preferences-no-mirror-exit 1 $LASTEXITCODE
        Assert-Equal windows-preferences-no-mirror-message $true ($messages.ToString().Contains('Start Context Raven'))
        Assert-Equal windows-preferences-no-mirror-no-write $before ([IO.Directory]::GetFileSystemEntries($directory).Count)
        [IO.File]::WriteAllText($mirror, '{"version":1,"folders":[],"opens":["png"]}')
        $before = [IO.Directory]::GetFileSystemEntries($directory).Count
        & $command images off
        Assert-Equal windows-preferences-legacy-exit 1 $LASTEXITCODE
        Assert-Equal windows-preferences-legacy-message $true ($messages.ToString().Contains('Update or start Context Raven'))
        Assert-Equal windows-preferences-legacy-no-write $before ([IO.Directory]::GetFileSystemEntries($directory).Count)
        [IO.File]::WriteAllText($mirror, '{"version":1,"opens":["md"],"kinds":{}}')
        [void] $messages.GetStringBuilder().Clear()
        & $command html off
        Assert-Equal windows-preferences-empty-kinds-exit 1 $LASTEXITCODE
        Assert-Equal windows-preferences-empty-kinds-message ('Update or start Context Raven to make the file-opening settings available.' + [Environment]::NewLine) ($messages.ToString())
        Assert-Equal windows-preferences-empty-kinds-no-write $before ([IO.Directory]::GetFileSystemEntries($directory).Count)
        $fixture = [IO.File]::ReadAllText((Join-Path $scripts '../../../tests/open-mirror.ts')).Split([char] 96)[1]
        [IO.File]::WriteAllText($mirror, $fixture)
        Assert-Equal windows-preferences-missing $allOn ((& $command) -join ',')
        Assert-Equal windows-preferences-list-no-write $false ([IO.File]::Exists($preferences))
        [IO.File]::WriteAllText($preferences, '{"version":1,"off":["images"],}')
        Assert-Equal windows-preferences-malformed $allOn ((& $command) -join ',')
        [IO.File]::WriteAllText($preferences, '{"version":2,"off":["images","future"],"extra":1}')
        Assert-Equal windows-preferences-version $allOn ((& $command) -join ',')
        Assert-OpenPreferencesUpdateRefused 'windows-preferences-version-update' $command $preferences $messages 'Update the Context Raven plugin to change file-opening settings.'
        [IO.File]::WriteAllText($preferences, '{"version":1,"off":["images","future",42]}')
        Assert-Equal windows-preferences-malformed-off $allOn ((& $command) -join ',')
        Assert-OpenPreferencesUpdateRefused 'windows-preferences-unreadable-update' $command $preferences $messages "Could not read file-opening settings. Remove $preferences to reset them."
        $duplicatePreferences = [ordered] @{
            'duplicate-off' = '{"version":1,"off":["future"],"off":["images"]}'
            'duplicate-off-null' = '{"version":1,"off":["images","future"],"off":null}'
            'duplicate-version' = '{"version":2,"version":1,"off":["images"]}'
            'duplicate-escaped-off' = '{"version":1,"off":["images"],"o\u0066f":[]}'
            'duplicate-escaped-version' = '{"version":1,"versi\u006fn":2,"off":["images"]}'
        }
        foreach ($example in $duplicatePreferences.GetEnumerator()) {
            $label = "windows-preferences-$($example.Key)"
            [IO.File]::WriteAllText($preferences, $example.Value)
            Assert-OpenPreferencesUpdateRefused "$label-update" $command $preferences $messages "Could not read file-opening settings. Remove $preferences to reset them."
            Assert-Equal "$label-list" $allOn ((& $command) -join ',')
        }
        [IO.File]::WriteAllText($preferences, '{"version":1,"off":["images"],"extra":[{"off":null,"version":2},"off"],"note":"version"}')
        Assert-Equal windows-preferences-ignore-nested-keys $imagesOff ((& $command) -join ',')
        $seed = '{"version":1,"off":["future\u0020kind\n\"\\","images\u0000"]}'
        [IO.File]::WriteAllText($preferences, $seed)
        foreach ($kind in @('fonts', '../images', "images`nfonts")) {
            & $command $kind off
            Assert-Equal windows-preferences-unknown-exit 2 $LASTEXITCODE
        }
        Assert-Equal windows-preferences-valid-kinds $true ($messages.ToString().Contains("Valid kinds:`nhtml`nimages`nvideo-audio`nyaml-json"))
        & $command images maybe
        Assert-Equal windows-preferences-invalid-state 2 $LASTEXITCODE
        & $command images
        Assert-Equal windows-preferences-arity 2 $LASTEXITCODE
        Assert-Equal windows-preferences-invalid-no-write $seed ([IO.File]::ReadAllText($preferences))
        Assert-Equal windows-preferences-off-result $imagesOff ((& $command images off) -join ',')
        Assert-Equal windows-preferences-off-persisted $imagesOff ((& $command) -join ',')
        $saved = [IO.File]::ReadAllText($preferences) | ConvertFrom-Json
        $old = $seed | ConvertFrom-Json
        Assert-Equal windows-preferences-preserve-unknown (($old.off + 'images') -join ',') ($saved.off -join ',')
        Assert-Equal windows-preferences-off-idempotent $imagesOff ((& $command images off) -join ',')
        $saved = [IO.File]::ReadAllText($preferences) | ConvertFrom-Json
        Assert-Equal windows-preferences-no-duplicate 1 @($saved.off | Where-Object { [string]::Equals($_, 'images', [StringComparison]::Ordinal) }).Count
        $before = [IO.File]::ReadAllText($preferences)
        $oldLink = Join-Path $directory 'original-preferences.json'
        [void] (New-Item -ItemType HardLink -Path $oldLink -Value $preferences)
        try {
            Assert-Equal windows-preferences-atomic-update-result $allOn ((& $command images on) -join ',')
            Assert-Equal windows-preferences-atomic-old-link $before ([IO.File]::ReadAllText($oldLink))
        } finally { [IO.File]::Delete($oldLink) }
        Assert-Equal windows-preferences-atomic-new-path $allOn ((& $command) -join ',')
        & $command images off | Out-Null
        $before = [IO.File]::ReadAllText($preferences)
        $locked = [IO.File]::Open($preferences, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::Read)
        try {
            & $command images on
            Assert-Equal windows-preferences-rename-failure 1 $LASTEXITCODE
        } finally { $locked.Dispose() }
        Assert-Equal windows-preferences-failed-write-keeps-prior $before ([IO.File]::ReadAllText($preferences))
        Assert-Equal windows-preferences-failed-write-cleans-stage 2 ([IO.Directory]::GetFileSystemEntries($directory).Count)
        Assert-Equal windows-preferences-on-result $allOn ((& $command images on) -join ',')
        $saved = [IO.File]::ReadAllText($preferences) | ConvertFrom-Json
        Assert-Equal windows-preferences-on-preserves-unknown ($old.off -join ',') ($saved.off -join ',')
        [IO.File]::Delete($preferences)
        Assert-Equal windows-preferences-new-file $imagesOff ((& $command images off) -join ',')
        $bytes = [IO.File]::ReadAllBytes($preferences)
        Assert-Equal windows-preferences-utf8-no-bom 123 $bytes[0]
        $saved = [Text.Encoding]::UTF8.GetString($bytes) | ConvertFrom-Json
        Assert-Equal windows-preferences-off-array $true ($saved.off -is [array])
        Assert-Equal windows-preferences-one-entry 1 $saved.off.Count
        Assert-Equal windows-preferences-numeric-version $true (($saved.version -is [int] -or $saved.version -is [long]) -and $saved.version -eq 1)
        $newMirror = $fixture.Replace('"html":["htm","html"]', '"html":["htm","html"], "extra":["ext"]')
        [IO.File]::WriteAllText($mirror, $newMirror)
        $expected = $imagesOff.Replace('html on,', 'html on,extra off,')
        Assert-Equal windows-preferences-mirror-defined-kind $expected ((& $command extra off) -join ',')
        'PASS Windows file-opening preferences on disk'
    } finally {
        [Console]::SetError($previousError)
        $messages.Dispose()
        $env:CONTEXT_RAVEN_MIRROR = $previous
    }
}

function Assert-Seen ($Label, $Path, $Client, $Manifest, $Root, $Started) {
    Assert-Equal "$Label-exists" $true ([IO.File]::Exists($Path))
    $stamp = [IO.File]::ReadAllText($Path) | ConvertFrom-Json
    Assert-Equal "$Label-keys" 'client,lastSeen,pluginVersion,projectRoot' (($stamp.PSObject.Properties.Name | Sort-Object) -join ',')
    Assert-Equal "$Label-client" $Client $stamp.client
    Assert-Equal "$Label-version" (([IO.File]::ReadAllText($Manifest) | ConvertFrom-Json).version) $stamp.pluginVersion
    Assert-Equal "$Label-root" $Root $stamp.projectRoot
    if (($stamp.lastSeen -isnot [long] -and $stamp.lastSeen -isnot [int]) -or
        $stamp.lastSeen -lt $Started -or $stamp.lastSeen -gt [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()) {
        throw 'FAIL windows-seen-timestamp'
    }
    Assert-PrivateSeenFile $Path
}

function Assert-PrivateSeenFile ($Path) {
    $acl = Get-Acl -LiteralPath $Path
    $rules = $acl.GetAccessRules($true, $true, [Security.Principal.SecurityIdentifier])
    $user = [Security.Principal.WindowsIdentity]::GetCurrent().User
    if (!$acl.AreAccessRulesProtected -or $rules.Count -ne 1 -or $rules[0].IdentityReference -ne $user -or
        $rules[0].FileSystemRights -ne 'FullControl' -or $rules[0].AccessControlType -ne 'Allow') {
        throw 'FAIL windows-seen-mode'
    }
}

function Assert-Activity ($Label, $Path, $Agent) {
    Assert-Equal "$Label-exists" $true ([IO.File]::Exists($Path))
    $record = [IO.File]::ReadAllText($Path) | ConvertFrom-Json
    $stamp = [IO.File]::ReadAllText($Agent) | ConvertFrom-Json
    Assert-Equal "$Label-keys" 'client,lastSeen,projectRoot' (($record.PSObject.Properties.Name | Sort-Object) -join ',')
    Assert-Equal "$Label-client" $stamp.client $record.client
    Assert-Equal "$Label-root" $stamp.projectRoot $record.projectRoot
    Assert-Equal "$Label-time" $stamp.lastSeen $record.lastSeen
    Assert-PrivateSeenFile $Path
}

function Invoke-PromptHook ($Text, $Directory, $Client, $Mirror, $PluginRoot, $TimeoutSeconds, $ExpectedExit = 0) {
    # Quote one Windows process argument, preserving embedded quotes and backslashes.
    $argument = [regex]::Replace($Text, '(\\*)"', '$1$1\"')
    $argument = [regex]::Replace($argument, '(\\+)$', '$1$1')
    $start = [Diagnostics.ProcessStartInfo]::new('powershell.exe', ('-NoProfile -ExecutionPolicy Restricted -Command "' + $argument + '"'))
    $start.UseShellExecute = $false
    $start.WorkingDirectory = $Directory
    $start.RedirectStandardOutput = $true
    $start.RedirectStandardError = $true
    $start.EnvironmentVariables['CONTEXT_RAVEN_MIRROR'] = $Mirror
    $start.EnvironmentVariables['CLAUDE_PLUGIN_ROOT'] = $PluginRoot
    $start.EnvironmentVariables.Remove('PLUGIN_ROOT')
    if ($Client -eq 'codex') { $start.EnvironmentVariables['PLUGIN_ROOT'] = $PluginRoot }
    $process = [Diagnostics.Process]::Start($start)
    try {
        $stdout = $process.StandardOutput.ReadToEndAsync()
        $stderr = $process.StandardError.ReadToEndAsync()
        if ($TimeoutSeconds) {
            if (!$process.WaitForExit([int] ($TimeoutSeconds * 1000))) { $process.Kill(); throw 'FAIL windows-prompt-timeout' }
        } else { $process.WaitForExit() }
        Assert-Equal windows-prompt-exit $ExpectedExit $process.ExitCode
        Assert-Equal windows-prompt-output '' ($stdout.Result + $stderr.Result)
    } finally { $process.Dispose() }
}

function Test-PromptHooks ($Work, $Project, $Linked, $Second, $ProjectActivity, $Plugin, $CodexManifest) {
    $hooks = @{
        'claude-code' = ([IO.File]::ReadAllText($hookFile) | ConvertFrom-Json).hooks.UserPromptSubmit[0].hooks[0]
        'codex' = ([IO.File]::ReadAllText($CodexManifest) | ConvertFrom-Json).hooks.hooks.UserPromptSubmit[0].hooks[0]
    }
    $codexText = $hooks['codex'].command
    Assert-Equal windows-prompt-in-process $true ($codexText.Contains('& "$env:PLUGIN_ROOT/skills/context-raven/scripts/status.ps1" --prompt'))
    Assert-Equal windows-prompt-no-nested $false ($codexText -match '(?i)powershell(?:\.exe)?\s')
    foreach ($client in $hooks.Keys) {
        $data = Join-Path $Work "prompt-$client"
        $mirror = Join-Path $data 'mirror.json'
        $activity = Join-Path $data 'activity'
        $record = Join-Path $activity ([IO.Path]::GetFileName($ProjectActivity))
        $text = $hooks[$client].command
        $timeoutProperty = $hooks[$client].PSObject.Properties['timeout']
        $timeout = if ($null -ne $timeoutProperty) { $timeoutProperty.Value } else { $null }
        if ($client -eq 'codex') {
            # Replacing the final exit proves status.ps1 returned to this command.
            $probe = $text -replace 'exit 0$', 'exit 37'
            Assert-Equal windows-prompt-exit-probe $false ($probe -ceq $text)
            Invoke-PromptHook $probe $Linked $client $mirror $Plugin $timeout 37
        }
        Invoke-PromptHook $text $Linked $client $mirror $Plugin $timeout
        Assert-Equal windows-prompt-missing $false ([IO.Directory]::Exists($data))
        [void] [IO.Directory]::CreateDirectory($data)
        Invoke-PromptHook $text $Work $client $mirror $Plugin $timeout
        $agent = Join-Path $data "agents/$client.json"
        $version = ([IO.File]::ReadAllText($CodexManifest) | ConvertFrom-Json).version
        Assert-Equal windows-prompt-agent-missing $true ([IO.File]::Exists($agent))
        Assert-Equal windows-prompt-outside 1 ([IO.Directory]::GetFileSystemEntries($data)).Length
        Assert-Equal windows-prompt-agent-outside $null ([IO.File]::ReadAllText($agent) | ConvertFrom-Json).projectRoot
        Invoke-PromptHook $text $Linked $client $mirror $Plugin $timeout
        Assert-Equal windows-prompt-first $true ([IO.File]::Exists($record))
        $stale = [IO.File]::ReadAllText($record) | ConvertFrom-Json
        $stale.lastSeen = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds() - 3590000
        [IO.File]::WriteAllText($record, ($stale | ConvertTo-Json -Compress))
        Invoke-PromptHook $text $Linked $client $mirror $Plugin $timeout
        Assert-Equal windows-prompt-hour $stale.lastSeen (([IO.File]::ReadAllText($record) | ConvertFrom-Json).lastSeen)
        $stale.lastSeen = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds() + 3600000
        [IO.File]::WriteAllText($record, ($stale | ConvertTo-Json -Compress))
        $before = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
        Invoke-PromptHook $text $Linked $client $mirror $Plugin $timeout
        $seen = ([IO.File]::ReadAllText($record) | ConvertFrom-Json).lastSeen
        Assert-Equal windows-prompt-future $true ($seen -ge $before -and $seen -le [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds())
        $stale.lastSeen = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds() - 3700000
        [IO.File]::WriteAllText($record, ($stale | ConvertTo-Json -Compress))
        $before = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
        Invoke-PromptHook $text $Linked $client $mirror $Plugin $timeout
        $seen = ([IO.File]::ReadAllText($record) | ConvertFrom-Json).lastSeen
        Assert-Equal windows-prompt-time $true ($seen -ge $before -and $seen -le [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds())
        $expected = Join-Path $Work "expected-$client.json"
        [IO.File]::WriteAllText($expected, (@{client=$client; projectRoot=$Project; lastSeen=$seen} | ConvertTo-Json))
        Assert-Activity windows-prompt $record $expected
        [IO.File]::SetLastWriteTimeUtc($record, [DateTime]::UtcNow.AddDays(-1))
        $mtime = [IO.File]::GetLastWriteTimeUtc($record)
        $bytes = [Convert]::ToBase64String([IO.File]::ReadAllBytes($record))
        Invoke-PromptHook $text $Linked $client $mirror $Plugin $timeout
        Assert-Equal windows-prompt-mtime $mtime ([IO.File]::GetLastWriteTimeUtc($record))
        Assert-Equal windows-prompt-bytes $bytes ([Convert]::ToBase64String([IO.File]::ReadAllBytes($record)))
        $newer = Join-Path $Work "plugin-0.10.0-$client"
        Copy-Item -LiteralPath $Plugin -Destination $newer -Recurse
        foreach ($name in '.claude-plugin', '.codex-plugin') {
            $manifest = Join-Path $newer "$name/plugin.json"
            [IO.File]::WriteAllText($manifest, [IO.File]::ReadAllText($manifest).Replace("`"version`": `"$version`"", '"version": "0.10.0"'))
        }
        # label, recorded version, age in ms (negative: in the future), plugin that runs, version expected afterwards ($null: bytes unchanged)
        foreach ($case in @(
                @('lower', '0.0.1', 0, $Plugin, $version), @('numeric', '0.9.0', 0, $newer, '0.10.0'),
                @('higher', '99.0.0', 3700000, $Plugin, $null), @('unfamiliar', '0.0.1-beta', 3700000, $Plugin, $null),
                @('fresh', $version, 3590000, $Plugin, $null), @('hour', $version, 3700000, $Plugin, $version),
                @('future', $version, -3600000, $Plugin, $version), @('blank', '   ', 0, $Plugin, $version),
                @('oversized', '99.0.0', 0, $Plugin, $version), @('broken', $null, 0, $Plugin, $version))) {
            $label, $recorded, $age, $root, $after = $case
            $json = if ($null -eq $recorded) { '{' } else {
                $projectRoot = if ($label -eq 'oversized') { 'x' * 20000 } else { $null }
                @{ client = $client; pluginVersion = $recorded; projectRoot = $projectRoot
                    lastSeen = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds() - $age } | ConvertTo-Json -Compress
            }
            [IO.File]::WriteAllText($agent, $json)
            $before = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
            Invoke-PromptHook $text $Linked $client $mirror $root $timeout
            if ($null -ne $after) {
                $seen = ([IO.File]::ReadAllText($agent) | ConvertFrom-Json).lastSeen
                Assert-Equal "windows-prompt-agent-$label-time" $true ($seen -ge $before -and $seen -le [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds())
            }
            if ($null -eq $after) { Assert-Equal "windows-prompt-agent-$label" $json ([IO.File]::ReadAllText($agent)) }
            else { Assert-Equal "windows-prompt-agent-$label" $after ([IO.File]::ReadAllText($agent) | ConvertFrom-Json).pluginVersion }
        }
        [IO.File]::WriteAllText($record, (@{ client = $client; projectRoot = 'x' * 20000
                    lastSeen = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds() } | ConvertTo-Json -Compress))
        Invoke-PromptHook $text $Linked $client $mirror $Plugin $timeout
        Assert-Equal windows-prompt-activity-oversized $true ([IO.FileInfo]::new($record).Length -le 16384)
        $original = Get-Acl -LiteralPath $activity
        $acl = Get-Acl -LiteralPath $activity
        $user = [Security.Principal.WindowsIdentity]::GetCurrent().User
        $acl.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new($user, 'CreateFiles', 'Deny'))
        try {
            Set-Acl -LiteralPath $activity -AclObject $acl
            Invoke-PromptHook $text $Second $client $mirror $Plugin $timeout
            Assert-Equal windows-prompt-read-only 1 ([IO.Directory]::GetFileSystemEntries($activity)).Length
        } finally { Set-Acl -LiteralPath $activity -AclObject $original }
    }
    'PASS Windows Claude and Codex prompt hooks refresh activity and agent records'
}

function Test-Seen ($Work) {
    $envNames = @('CLAUDE_PLUGIN_ROOT', 'CLAUDECODE', 'PLUGIN_ROOT', 'CODEX_THREAD_ID', 'CONTEXT_RAVEN_MIRROR',
        'CONTEXT_RAVEN_SEEN_CLIENT', 'GIT_DIR', 'GIT_WORK_TREE', 'GIT_COMMON_DIR', 'CODEX_HOME', 'CLAUDE_CONFIG_DIR')
    $saved = @{}
    foreach ($name in $envNames) {
        $saved[$name] = [Environment]::GetEnvironmentVariable($name, 'Process')
        [Environment]::SetEnvironmentVariable($name, $null, 'Process')
    }
    Push-Location $Work
    try {
        $plugin = [IO.Path]::GetFullPath((Join-Path $scripts '../../..'))
        $claudeManifest = Join-Path $plugin '.claude-plugin/plugin.json'
        $codexManifest = Join-Path $plugin '.codex-plugin/plugin.json'
        $project = Join-Path $Work (([char]0xDA).ToString() + 'cty seen')
        [void] [IO.Directory]::CreateDirectory((Join-Path $project 'child'))
        & git.exe init -q $project
        if ($LASTEXITCODE -ne 0) { throw 'FAIL windows-seen-fixture-git' }
        & git.exe -C $project -c 'user.name=Test Fixture' -c 'user.email=test@example.invalid' `
            -c "core.hooksPath=$Work/empty-git-hooks" -c 'commit.gpgsign=false' commit -q --allow-empty -m 'Activity fixture'
        if ($LASTEXITCODE -ne 0) { throw 'FAIL windows-seen-fixture-commit' }
        $linked = Join-Path $Work 'seen-linked'
        & git.exe -C $project worktree add -q --detach $linked
        if ($LASTEXITCODE -ne 0) { throw 'FAIL windows-seen-fixture-worktree' }
        $alias = Join-Path $Work 'seen-junction'
        [void] (New-Item -ItemType Junction -Path $alias -Target $project)
        Set-Location (Join-Path $project 'child')
        $data = Join-Path $Work 'seen-data'
        $agents = Join-Path $data 'agents'
        $activity = Join-Path $data 'activity'
        $env:CONTEXT_RAVEN_MIRROR = Join-Path $data 'mirror.json'
        $env:CLAUDE_PLUGIN_ROOT = $plugin
        $command = [scriptblock]::Create($hook.command)
        $started = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
        Invoke-PromptHook $hook.command (Join-Path $project 'child') 'claude-code' $env:CONTEXT_RAVEN_MIRROR $plugin 10
        $claude = Join-Path $agents 'claude-code.json'
        Assert-Seen windows-seen-session-start $claude claude-code $claudeManifest $project $started
        $records = [IO.Directory]::GetFileSystemEntries($activity)
        Assert-Equal windows-seen-activity-first-file 1 $records.Length
        $projectActivity = $records[0]
        Assert-Activity windows-seen-activity-claude $projectActivity $claude

        # Execute each Git Bash branch's captured arguments under a Restricted parent process.
        foreach ($event in @('session-start', 'prompt')) {
            $source = if ($event -eq 'prompt') {
                ([IO.File]::ReadAllText($hookFile) | ConvertFrom-Json).hooks.UserPromptSubmit[0].hooks[0].command
            } else { $hook.command }
            $match = [regex]::Match($source, '(?m)^\s*Windows_NT\) powershell\.exe (-NoProfile) (?:-ExecutionPolicy (Bypass) )?(-File) "(\$scripts/status\.ps1)" (--(?:session-start|prompt)) >/dev/null 2>&1 ;;$')
            Assert-Equal "windows-git-bash-$event-command" $true $match.Success
            $bashData = Join-Path $Work "seen-git-bash-$event"
            [void] [IO.Directory]::CreateDirectory($bashData)
            $policy = if ($match.Groups[2].Success) { '-ExecutionPolicy Bypass ' } else { '' }
            $bashText = '& powershell.exe -NoProfile ' + $policy + '-File "' + (Join-Path $scripts 'status.ps1') + '" ' + $match.Groups[5].Value + ' *> $null; exit 0'
            Invoke-PromptHook $bashText (Join-Path $project 'child') 'claude-code' (Join-Path $bashData 'mirror.json') $plugin 10
            if ($event -eq 'session-start') {
                Assert-Seen windows-policy-claude-sh-session (Join-Path $bashData 'agents/claude-code.json') claude-code $claudeManifest $project $started
            } else {
                Assert-Equal windows-policy-claude-sh-prompt $true ([IO.File]::Exists((Join-Path $bashData ('activity/' + [IO.Path]::GetFileName($projectActivity)))))
            }
        }
        $env:CONTEXT_RAVEN_MIRROR = Join-Path $data 'mirror.json'

        $old = [IO.File]::ReadAllText($claude)
        $env:PLUGIN_ROOT = $plugin
        $output = @(& $command 2>&1)
        Assert-Equal windows-seen-hook-guard-output 0 $output.Count
        Assert-Equal windows-seen-hook-guard $old ([IO.File]::ReadAllText($claude))
        Assert-Equal windows-seen-hook-guard-only-claude 1 ([IO.Directory]::GetFileSystemEntries($agents)).Length

        # Use a path with spaces and distinguish the Claude fallback from the real Codex version.
        $hookPlugin = Join-Path $Work 'Codex plugin'
        Copy-Item -LiteralPath $plugin -Destination $hookPlugin -Recurse -Force
        [IO.File]::WriteAllText((Join-Path $hookPlugin '.claude-plugin/plugin.json'), '{"version":"0.0.0-fixture"}')
        # Codex supplies both plugin roots but no thread ID at session start.
        $env:PLUGIN_ROOT = $hookPlugin
        $env:CODEX_THREAD_ID = $null
        $env:CONTEXT_RAVEN_SEEN_CLIENT = $null
        $env:CLAUDE_PLUGIN_ROOT = $hookPlugin
        $codexHooks = ([IO.File]::ReadAllText($codexManifest) | ConvertFrom-Json).hooks.hooks.SessionStart
        $hookData = Join-Path $Work 'codex-hook-data'
        $env:CONTEXT_RAVEN_MIRROR = Join-Path $hookData 'mirror.json'
        foreach ($index in 0, 1) {
            # Preserve embedded quotes through Windows PowerShell 5.1 native argument passing.
            $text = $codexHooks[$index].hooks[0].command
            if ($PSVersionTable.PSVersion -lt [version]'7.3' -or $PSNativeCommandArgumentPassing -eq 'Legacy') {
                $text = $text.Replace('"', '\"')
            }
            $output = @(& powershell.exe -NoProfile -ExecutionPolicy Restricted -Command $text 2>&1)
            Assert-Equal "windows-codex-hook-$index-exit" 0 $LASTEXITCODE
            Assert-Equal "windows-codex-hook-$index-output" 0 $output.Count
            if ($index -eq 0) {
                Assert-Equal windows-codex-auto-no-stamp $false ([IO.Directory]::Exists((Join-Path $hookData 'agents')))
            }
        }
        Assert-Seen windows-codex-hook (Join-Path $hookData 'agents/codex.json') codex $codexManifest $project $started
        'PASS Codex hooks are silent and only status records Codex in PowerShell'
        $env:PLUGIN_ROOT = $plugin
        $env:CLAUDE_PLUGIN_ROOT = $plugin
        $env:CONTEXT_RAVEN_MIRROR = Join-Path $data 'mirror.json'

        $env:CLAUDECODE = '1'
        $env:CODEX_THREAD_ID = 'fixture'
        foreach ($clientName in 'claude', 'codex') {
            $cache = Join-Path $Work ".$clientName/plugins/cache"
            [void] [IO.Directory]::CreateDirectory($cache)
            Copy-Item -LiteralPath $plugin -Destination $cache -Recurse -Force
        }
        $codexStatus = Join-Path $Work '.codex/plugins/cache/context-raven/skills/context-raven/scripts/status.ps1'
        $claudeStatus = Join-Path $Work '.claude/plugins/cache/context-raven/skills/context-raven/scripts/status.ps1'
        $env:CODEX_HOME = Join-Path $Work '.codex'
        $env:CLAUDE_CONFIG_DIR = Join-Path $Work '.claude'
        $statusScript = $codexStatus
        $activityLink = Join-Path $Work 'seen-original-activity.json'
        $oldActivity = [IO.File]::ReadAllText($projectActivity)
        [void] (New-Item -ItemType HardLink -Path $activityLink -Value $projectActivity)
        & $statusScript --help | Out-Null
        $codex = Join-Path $agents 'codex.json'
        Assert-Seen windows-seen-codex $codex codex $codexManifest $project $started
        Assert-Equal windows-seen-activity-atomic $oldActivity ([IO.File]::ReadAllText($activityLink))
        Assert-Equal windows-seen-activity-same-root $projectActivity ([IO.Directory]::GetFileSystemEntries($activity) -join ',')
        Assert-Activity windows-seen-activity-last-writer $projectActivity $codex
        foreach ($location in @($project, $alias, $linked)) {
            Set-Location $location
            [IO.File]::Delete($codex)
            & $statusScript --help | Out-Null
            Assert-Seen windows-seen-main-worktree $codex codex $codexManifest $project $started
            Assert-Activity windows-seen-activity-main-worktree $projectActivity $codex
        }
        [IO.Directory]::Delete($alias)

        $second = Join-Path $Work 'second-project'
        & git.exe init -q $second
        if ($LASTEXITCODE -ne 0) { throw 'FAIL windows-seen-fixture-second-root' }
        Test-PromptHooks $Work $project $linked $second $projectActivity $plugin $codexManifest
        Set-Location $second
        $oldActivity = [IO.File]::ReadAllText($projectActivity)
        & $statusScript --help | Out-Null
        $records = [IO.Directory]::GetFileSystemEntries($activity)
        Assert-Equal windows-seen-activity-two-roots 2 $records.Length
        Assert-Equal windows-seen-activity-first-root $oldActivity ([IO.File]::ReadAllText($projectActivity))
        $secondActivity = $records | Where-Object { $_ -cne $projectActivity }
        Assert-Activity windows-seen-activity-second-root $secondActivity $codex

        $old = [IO.File]::ReadAllText($codex)
        # A hard link tracks the original bytes without denying replacement of the destination.
        $hardLink = Join-Path $Work 'seen-original.json'
        [void] (New-Item -ItemType HardLink -Path $hardLink -Value $codex)
        Set-Location $Work
        & $statusScript --help | Out-Null
        Assert-Equal windows-seen-atomic $old ([IO.File]::ReadAllText($hardLink))
        Assert-Seen windows-seen-null $codex codex $codexManifest $null $started
        Assert-Equal windows-seen-activity-outside-git 2 ([IO.Directory]::GetFileSystemEntries($activity)).Length
        Assert-Equal windows-seen-cleanup 2 ([IO.Directory]::GetFileSystemEntries($agents)).Length

        Set-Location $project
        & $statusScript --help | Out-Null
        Assert-Seen windows-seen-before-non-filesystem $codex codex $codexManifest $project $started
        Set-Location Env:
        & $statusScript --help | Out-Null
        Assert-Seen windows-seen-non-filesystem $codex codex $codexManifest $null $started

        # A reader without delete sharing makes the real Windows rename fail.
        Set-Location $project
        $old = [IO.File]::ReadAllText($codex)
        $reader = [IO.File]::Open($codex, 'Open', 'Read', 'Read')
        try {
            $output = @(& $statusScript a b 2>&1)
            Assert-Equal windows-seen-failed-rename-exit 2 $LASTEXITCODE
            Assert-Equal windows-seen-failed-rename-output "status=unknown root=`nUse an existing directory with a single-line path." ($output -join "`n")
            Assert-Equal windows-seen-failed-rename-previous $old ([IO.File]::ReadAllText($codex))
            Assert-Equal windows-seen-failed-rename-cleanup 2 ([IO.Directory]::GetFileSystemEntries($agents)).Length
        } finally { $reader.Dispose() }

        $env:CLAUDE_PLUGIN_ROOT = $null
        $env:CLAUDECODE = $null
        $env:PLUGIN_ROOT = $null
        $env:CODEX_THREAD_ID = $null
        $statusScript = Join-Path $scripts 'status.ps1'
        foreach ($clientName in 'claude', 'codex') {
            if ($clientName -eq 'claude') {
                $installed = $claudeStatus
                $other = $codexStatus
                $env:CLAUDECODE = '1'
            } else {
                $installed = $codexStatus
                $other = $claudeStatus
                $env:CODEX_THREAD_ID = 'fixture'
            }
            foreach ($kind in 'repo', 'other', 'manual') {
                $label = "windows-seen-$clientName-$kind"
                $caseData = Join-Path $Work $label
                $env:CONTEXT_RAVEN_MIRROR = Join-Path $caseData 'mirror.json'
                switch ($kind) {
                    'repo' { & $statusScript --help | Out-Null }
                    'other' { & $other --help | Out-Null }
                    'manual' {
                        $env:CLAUDECODE = $null
                        $env:CODEX_THREAD_ID = $null
                        & $installed --help | Out-Null
                    }
                }
                $caseAgents = Join-Path $caseData 'agents'
                $stamp = Join-Path $caseAgents 'unknown.json'
                Assert-Equal $label 'unknown.json' ((Get-ChildItem -LiteralPath $caseAgents -Force).Name -join ',')
                Assert-Seen $label $stamp unknown $claudeManifest $project $started
                $caseActivity = [IO.Directory]::GetFiles((Join-Path $caseData 'activity'))
                Assert-Equal "$label-count" 1 $caseActivity.Length
                Assert-Activity "$label-activity" $caseActivity[0] $stamp
            }
        }
        $installedData = Join-Path $Work 'seen-installed-claude'
        $env:CONTEXT_RAVEN_MIRROR = Join-Path $installedData 'mirror.json'
        $env:CLAUDECODE = '1'
        & $claudeStatus --help | Out-Null
        Assert-Seen windows-seen-installed-claude (Join-Path $installedData 'agents/claude-code.json') claude-code $claudeManifest $project $started
        # A marketplace clone beside the cache is not the installed plugin.
        $marketplace = Join-Path $Work '.claude/plugins/marketplaces'
        [void] [IO.Directory]::CreateDirectory($marketplace)
        Copy-Item -LiteralPath $plugin -Destination $marketplace -Recurse -Force
        $marketplaceData = Join-Path $Work 'seen-claude-marketplace'
        $env:CONTEXT_RAVEN_MIRROR = Join-Path $marketplaceData 'mirror.json'
        & (Join-Path $marketplace 'context-raven/skills/context-raven/scripts/status.ps1') --help | Out-Null
        Assert-Equal windows-seen-claude-marketplace 'unknown.json' ((Get-ChildItem -LiteralPath (Join-Path $marketplaceData 'agents') -Force).Name -join ',')
        $env:CLAUDECODE = $null
        # A Git variable that the session inherited must not name another project.
        $otherProject = Join-Path $Work 'seen inherited git'
        & git.exe init -q $otherProject
        if ($LASTEXITCODE -ne 0) { throw 'FAIL windows-seen-inherited-git-fixture' }
        $inheritedData = Join-Path $Work 'seen-inherited-git-data'
        $env:CONTEXT_RAVEN_MIRROR = Join-Path $inheritedData 'mirror.json'
        $env:GIT_DIR = Join-Path $otherProject '.git'
        # From a subfolder: with GIT_DIR alone, Git calls the current folder the root.
        Push-Location (Join-Path $project 'child')
        try { & $statusScript --help | Out-Null } finally { $env:GIT_DIR = $null; Pop-Location }
        Assert-Seen windows-seen-inherited-git (Join-Path $inheritedData 'agents/unknown.json') unknown $claudeManifest $project $started
        $env:CONTEXT_RAVEN_MIRROR = Join-Path $data 'mirror.json'
        $agy = Join-Path $Work '.gemini/config/plugins/context-raven'
        $agySkill = Join-Path $agy 'skills/context-raven'
        [void] [IO.Directory]::CreateDirectory($agySkill)
        Copy-Item -LiteralPath $scripts -Destination $agySkill -Recurse
        $agyManifest = Join-Path $agy 'plugin.json'
        [IO.File]::WriteAllText($agyManifest, '{"name":"context-raven","version":"18.29.37"}')
        & "$agySkill/scripts/status.ps1" --help | Out-Null
        Assert-Seen windows-seen-antigravity (Join-Path $agents 'antigravity.json') antigravity $agyManifest $project $started
        # Antigravity runs its hooks with cmd.exe, which has no sh here. They must answer {} and stay silent.
        $agyHooks = ([IO.File]::ReadAllText((Join-Path $plugin 'hooks.json')) | ConvertFrom-Json).'context-raven'
        foreach ($event in 'SessionStart', 'PreInvocation') {
            $start = [Diagnostics.ProcessStartInfo]::new($env:ComSpec, ('/d /s /c "{0}"' -f $agyHooks.$event[0].command))
            $start.WorkingDirectory = $plugin
            $start.UseShellExecute = $false
            $start.CreateNoWindow = $true
            $start.RedirectStandardInput = $start.RedirectStandardOutput = $start.RedirectStandardError = $true
            $process = [Diagnostics.Process]::Start($start)
            $process.StandardInput.Close()
            $answer = $process.StandardOutput.ReadToEnd()
            $problem = $process.StandardError.ReadToEnd()
            $process.WaitForExit()
            Assert-Equal "windows-antigravity-hook-stderr-$event" '' $problem
            Assert-Equal "windows-antigravity-hook-exit-$event" 0 $process.ExitCode
            Assert-Equal "windows-antigravity-hook-output-$event" '{}' $answer.Trim()
        }

        $blocked = Join-Path $Work 'seen-blocked'
        [void] [IO.Directory]::CreateDirectory($blocked)
        [IO.File]::WriteAllText((Join-Path $blocked 'agents'), 'blocks directory creation')
        $unknown = Join-Path $agents 'unknown.json'
        foreach ($script in Get-ChildItem -LiteralPath $scripts -Filter '*.ps1') {
            # Preferences have their own check that the config contains only the mirror and preference file
            # (the same exception as tests/run.sh).
            if ($script.Name -eq 'open-preferences.ps1') { continue }
            [IO.File]::Delete($unknown)
            $env:CONTEXT_RAVEN_MIRROR = Join-Path $data 'mirror.json'
            $output = @(& $script.FullName --help 2>&1)
            Assert-Equal "windows-seen-entry-exit-$($script.Name)" 0 $LASTEXITCODE
            Assert-Seen "windows-seen-entry-$($script.Name)" $unknown unknown $claudeManifest $project $started
            $env:CONTEXT_RAVEN_MIRROR = Join-Path $blocked 'mirror.json'
            $blockedOutput = @(& $script.FullName --help 2>&1)
            Assert-Equal "windows-seen-failure-exit-$($script.Name)" 0 $LASTEXITCODE
            Assert-Equal "windows-seen-failure-output-$($script.Name)" ($output -join "`n") ($blockedOutput -join "`n")
        }
        $env:CLAUDE_PLUGIN_ROOT = $plugin
        $output = @(& $command 2>&1)
        Assert-Equal windows-seen-hook-failure-output 0 $output.Count
        $env:CLAUDE_PLUGIN_ROOT = $null
        $env:CONTEXT_RAVEN_MIRROR = $null
        & $statusScript --help | Out-Null
        $defaultStamp = Join-Path $env:APPDATA 'com.contextraven.desktop/agents/unknown.json'
        Assert-Seen windows-seen-default $defaultStamp unknown $claudeManifest $project $started
        'PASS seen stamps through the Claude hook and every PowerShell script'
    } finally {
        Pop-Location
        foreach ($name in $envNames) { [Environment]::SetEnvironmentVariable($name, $saved[$name], 'Process') }
    }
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
        if ($FilePath -cmatch '&request=([a-f0-9-]+)(&reveal=1)?$') {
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

function Assert-WatchRequest ([string] $Path, [long] $StartedAt, [bool] $Reveal = $false) {
    $watch = $fixtureState.watch
    $suffix = if ($Reveal) { '&reveal=1' } else { '' }
    if ($watch.Url -cnotmatch ('&request=([a-f0-9]{8}-[a-f0-9]{4}-4[a-f0-9]{3}-[89ab][a-f0-9]{3}-[a-f0-9]{12})' + $suffix + '$')) {
        throw 'FAIL windows-watch-request-id: opener did not get a lowercase UUIDv4'
    }
    Assert-Equal windows-watch-request-url ((Get-ExpectedWatchUrl $Path) + '&request=' + $Matches[1] + $suffix) $watch.Url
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
    Test-OpenPreferences $work
    Test-Seen $work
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
    Assert-Equal watch-reveal ((Get-ExpectedWatchUrl $watched) + '&reveal=1') (& "$scripts/watch.ps1" --print-url --reveal $watched)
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

    $startedAt = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
    & "$scripts/watch.ps1" --reveal $special | Out-Null
    Assert-WatchRequest $special $startedAt $true

    $inactiveData = Join-Path $work 'inactive-status'
    [void] [IO.Directory]::CreateDirectory($inactiveData)
    $env:CONTEXT_RAVEN_MIRROR = Join-Path $inactiveData 'mirror.json'
    $olderFolder = (New-Item -ItemType Directory -Path "$work/missing-flag").FullName
    @{
        version = 1; inactive = $true; folders = @(
            @{ path = $watched; inactive = $true }
            @{ path = $sibling; inactive = $false }
            @{ path = $olderFolder; metadata = @{ inactive = $true } }
            @{ path = $special; inactive = 'true' }
        )
    } | ConvertTo-Json -Compress -Depth 4 | Set-Content -LiteralPath $env:CONTEXT_RAVEN_MIRROR -Encoding UTF8
    Assert-Equal windows-status-inactive 'status=not-watched root=' ((& "$scripts/status.ps1" $watched)[0])
    Assert-Equal windows-status-inside-inactive 'status=not-watched root=' ((& "$scripts/status.ps1" $inside)[0])
    $handoffs = $fixtureState.handoffs.Count
    foreach ($activeFolder in @($sibling, $olderFolder, $special)) {
        Assert-Equal windows-status-active "status=watched root=$activeFolder" ((& "$scripts/status.ps1" $activeFolder)[0])
        Assert-Equal windows-watch-active 'This folder is watched.' (& "$scripts/watch.ps1" $activeFolder)
    }
    Assert-Equal windows-watch-active-handoffs $handoffs $fixtureState.handoffs.Count
    Assert-Equal windows-watch-active-requests $false ([IO.Directory]::Exists((Join-Path $inactiveData 'watch-requests')))
    $inactiveStartedAt = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
    Assert-Equal windows-watch-inactive-handoff 'Sent the folder to Context Raven.' (& "$scripts/watch.ps1" $watched)
    Assert-Equal windows-watch-inactive-link-count ($handoffs + 1) $fixtureState.handoffs.Count
    Assert-WatchRequest $watched $inactiveStartedAt
    'PASS inactive status and explicit watch handoff'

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
        Assert-Equal $label ((Get-ExpectedWatchUrl $covered.Path) + '&reveal=1') $fixtureState.watch.Url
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
    $missingProject = Join-Path $work 'missing-project'
    & git.exe init -q $missingProject
    if ($LASTEXITCODE -ne 0) { throw 'FAIL windows-seen-fixture-missing-app' }
    Push-Location $missingProject
    try { & "$scripts/watch.ps1" $special | Out-Null }
    finally { Pop-Location }
    Assert-Equal windows-watch-app-missing-handoffs ($handoffs + 1) $fixtureState.handoffs.Count
    Assert-Equal windows-watch-app-missing $url $fixtureState.watch.Url
    $created = Get-ChildItem -LiteralPath $missingData -Force | Sort-Object Name
    Assert-Equal windows-seen-app-missing-config 'activity,agents' ($created.Name -join ',')
    Assert-Equal windows-seen-app-missing-directories 2 @($created | Where-Object { $_.PSIsContainer }).Count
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
    # Install handoffs are counted from here: earlier blocks open files and watch links.
    $installBase = $fixtureState.handoffs.Count
    Write-InstallFixture $artifact
    $output = @(& "$scripts/install.ps1")
    Assert-InstallRefusal windows-install-consent 'result=refused reason=consent' $LASTEXITCODE $output ($installBase + 0) 0 0
    $env:CONTEXT_RAVEN_TEST = $null
    $output = @(& "$scripts/install.ps1" --yes)
    Assert-InstallRefusal windows-install-local-manifest 'result=refused reason=host' $LASTEXITCODE $output ($installBase + 0) 0 0
    $env:CONTEXT_RAVEN_MANIFEST_URL = 'https://downloads.contextraven.com/desktop/downloads.json'
    $output = @(& "$scripts/install.ps1" --yes)
    Assert-InstallRefusal windows-install-local-artifact 'result=refused reason=host' $LASTEXITCODE $output ($installBase + 0) 0 1
    $fixtureState.downloadAttempts = 0
    $env:CONTEXT_RAVEN_MANIFEST_URL = ([uri] $fixtureState.manifestPath).AbsoluteUri
    $env:CONTEXT_RAVEN_TEST = '1'

    [IO.File]::AppendAllText($fixtureState.manifestPath, (' ' * 65536))
    $output = @(& "$scripts/install.ps1" --yes)
    Assert-InstallRefusal windows-install-manifest-limit 'result=refused reason=download' $LASTEXITCODE $output ($installBase + 0) 0 0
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
        Assert-InstallRefusal "windows-install-$case" "result=refused reason=$reason" $LASTEXITCODE $output ($installBase + 0) 0 0
    }
    Write-InstallFixture $artifact
    $netmark = 'Netmark s. r. o.'
    $netmarkSubject = 'CN=Netmark s. r. o., O=Netmark s. r. o., C=SK'
    $fixtureState.signature = 'HashMismatch'
    $fixtureState.signerSubject = $netmarkSubject
    $fixtureState.signerName = $netmark
    $output = @(& "$scripts/install.ps1" --yes)
    Assert-InstallRefusal windows-install-bad-signature 'result=refused reason=signature' $LASTEXITCODE $output ($installBase + 0) 1 0
    Assert-Equal windows-install-signature-detail 'signature=HashMismatch' $output[1]
    $fixtureState.signature = 'NotSigned'
    $fixtureState.signerSubject = $null
    $output = @(& "$scripts/install.ps1" --yes)
    Assert-InstallRefusal windows-install-unsigned 'result=refused reason=signature' $LASTEXITCODE $output ($installBase + 0) 2 0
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
        Assert-InstallRefusal "windows-install-$($publisher.Case)" 'result=refused reason=signature' $LASTEXITCODE $output ($installBase + 0) $expectedSignatureChecks 0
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
    Assert-Equal windows-install-netmark-handoffs ($installBase + 1) $fixtureState.handoffs.Count
    Assert-Equal windows-install-netmark-signature-checks $expectedSignatureChecks $fixtureState.signatureChecks

    Remove-Item -LiteralPath $marker
    $fixtureState.installerExit = 2
    $output = @(& "$scripts/install.ps1" --yes)
    $expectedSignatureChecks++
    Assert-InstallRefusal windows-install-process-exit 'result=refused reason=installer' $LASTEXITCODE $output ($installBase + 2) $expectedSignatureChecks 0

    $fixtureState.installerExit = 0
    $trustedManifest = 'https://downloads.contextraven.com/desktop/downloads.json'
    $trustedInstaller = 'https://downloads.contextraven.com/desktop/setup.exe'
    $env:CONTEXT_RAVEN_MANIFEST_URL = $trustedManifest
    $entry = $artifact.Clone()
    $entry.url = $trustedInstaller
    Write-InstallFixture $entry
    $fixtureState.curlFixtureStatus = '302'
    $output = @(& "$scripts/install.ps1" --yes)
    Assert-InstallRefusal windows-install-download-redirect 'result=refused reason=download' $LASTEXITCODE $output ($installBase + 2) $expectedSignatureChecks 1
    $fixtureState.curlFixtureStatus = '200'
    $fixtureState.curlFixtureExit = 63
    $output = @(& "$scripts/install.ps1" --yes)
    Assert-InstallRefusal windows-install-download-curl-exit 'result=refused reason=download' $LASTEXITCODE $output ($installBase + 2) $expectedSignatureChecks 2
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
    $claudeManifest = Join-Path $scripts '../../../.claude-plugin/plugin.json'
    $claudeVersion = ([IO.File]::ReadAllText($claudeManifest) | ConvertFrom-Json).version
    $expectedPlugin = "$claudeVersion $([char]0x00B7) unknown"
    $previousSeenClient = $env:CONTEXT_RAVEN_SEEN_CLIENT
    $previousClaudeCode = $env:CLAUDECODE
    $previousClaudeRoot = $env:CLAUDE_PLUGIN_ROOT
    $previousPluginRoot = $env:PLUGIN_ROOT
    $previousCodexThread = $env:CODEX_THREAD_ID
    try {
        $env:CONTEXT_RAVEN_SEEN_CLIENT = $null
        $env:CLAUDECODE = '1'
        $env:CLAUDE_PLUGIN_ROOT = $null
        $env:PLUGIN_ROOT = $null
        $env:CODEX_THREAD_ID = $null
        $preview = Invoke-Feedback --message $message --email $email --image $image --endpoint "$Endpoint/windows-preview/200"
        Assert-Equal feedback-preview-exit 3 $LASTEXITCODE
        if ($preview -cnotcontains $message -or $preview -cnotcontains 'Version: not installed') {
            throw 'FAIL Windows feedback preview literal message and version'
        }
        Assert-Equal feedback-preview-plugin $true ($preview -ccontains "Plugin: $expectedPlugin")
        $response = Invoke-Feedback --yes --message $message --email $email --image $image --endpoint "$Endpoint/windows-send/200"
        Assert-Equal feedback-send 0 $LASTEXITCODE
        Assert-Equal feedback-http 'HTTP 200' $response[0]
    } finally {
        $env:CONTEXT_RAVEN_SEEN_CLIENT = $previousSeenClient
        $env:CLAUDECODE = $previousClaudeCode
        $env:CLAUDE_PLUGIN_ROOT = $previousClaudeRoot
        $env:PLUGIN_ROOT = $previousPluginRoot
        $env:CODEX_THREAD_ID = $previousCodexThread
    }
    $response = Invoke-Feedback --yes --message $message --email $email --endpoint "$Endpoint/windows-rate/429"
    Assert-Equal feedback-rate-exit 1 $LASTEXITCODE
    if ($response -cnotcontains 'Please try again later.') { throw 'FAIL Windows feedback rate message' }

    $requests = @(Get-Content -LiteralPath $RequestLog | ForEach-Object { ConvertFrom-Json $_ })
    Assert-Equal feedback-preview-count 0 @($requests | Where-Object path -eq '/windows-preview/200').Count
    Assert-Equal feedback-rate-count 1 @($requests | Where-Object path -eq '/windows-rate/429').Count
    $send = @($requests | Where-Object path -eq '/windows-send/200')
    Assert-Equal feedback-send-count 1 $send.Count
    $platform = (Get-CimInstance Win32_OperatingSystem).Caption
    & $python (Join-Path $PSScriptRoot 'fixtures/check_feedback.py') $RequestLog $platform $image $message `
        'not installed' '/windows-send/200' $expectedPlugin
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
    # Git writes its objects read-only; clear that first, and never let a failed cleanup hide a FAIL above.
    try {
        Get-ChildItem -LiteralPath $work -Recurse -Force -File | ForEach-Object { $_.Attributes = 'Normal' }
        [IO.Directory]::Delete($work, $true)
    } catch {
        Write-Warning "cleanup of $work failed: $($_.Exception.Message)"
    }
}
