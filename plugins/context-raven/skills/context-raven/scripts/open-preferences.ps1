. "$PSScriptRoot/status.ps1"

function Read-OpenJson ([string] $File) {
    $utf8 = [Text.UTF8Encoding]::new($false, $true)
    $json = $utf8.GetString([IO.File]::ReadAllBytes($File))
    # ConvertFrom-Json can accept syntax outside JSON, such as trailing commas.
    $token = '\G(?:[ \t\r\n]+|"(?:[^"\\\x00-\x1f]|\\(?:["\\/bfnrt]|u[0-9a-fA-F]{4}))*"|[{}\[\]:]|,(?![ \t\r\n]*[}\]])|(?:true|false|null|-?(?:0|[1-9][0-9]*)(?:\.[0-9]+)?(?:[eE][+-]?[0-9]+)?)(?![ \t\r\n]*:))'
    $tokens = [regex]::Matches($json, $token)
    if ($json -cnotmatch '\A[ \t\r\n]*\{' -or $tokens.Count -eq 0 -or
        ($tokens[$tokens.Count - 1].Index + $tokens[$tokens.Count - 1].Length) -ne $json.Length) {
        throw 'Invalid JSON.'
    }
    $options = @{ ErrorAction = 'Stop' }
    if ((Get-Command ConvertFrom-Json).Parameters.ContainsKey('DateKind')) { $options.DateKind = 'String' }
    ConvertFrom-Json -InputObject $json @options
}

function Get-OpenField ($Record, [string] $Name) {
    if ($Record -is [pscustomobject]) {
        $Record.PSObject.Properties | Where-Object { [string]::Equals($_.Name, $Name, [StringComparison]::Ordinal) }
    }
}

function Test-OpenVersion ($Record) {
    $version = (Get-OpenField $Record 'version').Value
    return ($version -is [int] -or $version -is [long] -or $version -is [double] -or $version -is [decimal]) -and $version -eq 1
}

if ($args.Count -eq 1 -and $args[0] -ceq '--help') {
    'Usage: open-preferences.ps1 [<kind> on|off]'
    exit 0
}

$mirror = Get-RavenMirrorPath
if (!$mirror -or !(Test-Path -LiteralPath $mirror -PathType Leaf)) {
    [Console]::Error.WriteLine('Start Context Raven to make the file-opening settings available.')
    exit 1
}
try {
    $mirror = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($mirror)
    $record = Read-OpenJson $mirror
    $mapping = (Get-OpenField $record 'kinds').Value
    if (!(Test-OpenVersion $record) -or $mapping -isnot [pscustomobject]) { throw 'Kinds are unavailable.' }
    $kinds = @(
        foreach ($kind in $mapping.PSObject.Properties) {
            if (!$kind.Name -or $kind.Name -cmatch '[\x00-\x1f\x7f]' -or $kind.Value -isnot [array] -or
                @($kind.Value | Where-Object { $_ -isnot [string] }).Count) { throw 'Invalid kind.' }
            $kind.Name
        }
    )
    if (!$kinds.Count) { throw 'Kinds are unavailable.' }
} catch {
    [Console]::Error.WriteLine('Update or start Context Raven to make the file-opening settings available.')
    exit 1
}
$requested = $null
if ($args.Count -ne 0) {
    if ($args.Count -ne 2 -or [Array]::IndexOf($kinds, $args[0]) -lt 0 -or [Array]::IndexOf(@('on', 'off'), $args[1]) -lt 0) {
        [Console]::Error.WriteLine("Use <kind> on|off. Valid kinds:`n" + ($kinds -join "`n"))
        exit 2
    }
    $requested, $state = $args
}

$directory = [IO.Path]::GetDirectoryName($mirror)
$preferences = Join-Path $directory 'open-preferences.json'
[string[]] $off = @()
try {
    $record = Read-OpenJson $preferences
    $saved = (Get-OpenField $record 'off').Value
    if ((Test-OpenVersion $record) -and $saved -is [array] -and !@($saved | Where-Object { $_ -isnot [string] }).Count) {
        $off = $saved
    }
} catch { }

if ($requested) {
    if ($state -ceq 'on') { $off = @($off | Where-Object { ![string]::Equals($_, $requested, [StringComparison]::Ordinal) }) }
    elseif ([Array]::IndexOf($off, $requested) -lt 0) { $off += $requested }

    $temp = $null
    try {
        $json = @{ version = 1; off = $off } | ConvertTo-Json -Compress -ErrorAction Stop
        $staged = Join-Path $directory ('.open-preferences.' + [Guid]::NewGuid().ToString())
        $stream = [IO.File]::Open($staged, [IO.FileMode]::CreateNew)
        $temp = $staged
        try {
            $bytes = [Text.Encoding]::UTF8.GetBytes($json)
            $stream.Write($bytes, 0, $bytes.Length)
        } finally { $stream.Dispose() }
        if ([IO.File]::Exists($preferences)) { [IO.File]::Replace($temp, $preferences, [NullString]::Value) }
        else { [IO.File]::Move($temp, $preferences) }
    } catch {
        [Console]::Error.WriteLine('Could not save file-opening settings.')
        exit 1
    } finally {
        if ($temp) { try { [IO.File]::Delete($temp) } catch { } }
    }
}
foreach ($kind in $kinds) {
    $state = if ([Array]::IndexOf($off, $kind) -ge 0) { 'off' } else { 'on' }
    "$kind $state"
}
exit 0
