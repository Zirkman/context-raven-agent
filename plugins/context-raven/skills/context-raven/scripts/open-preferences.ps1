. "$PSScriptRoot/status.ps1"

function Assert-UniqueOpenPreferenceKeys ($Tokens) {
    $depth = 0
    $previous = ''
    $seen = @{}
    foreach ($token in $Tokens) {
        $text = $token.Value
        if ([char]::IsWhiteSpace($text[0])) { continue }
        if ($text -cin @('{', '[')) { $depth++ }
        elseif ($text -cin @('}', ']')) { $depth-- }
        elseif ($depth -eq 1 -and $previous -cin @('{', ',') -and $text[0] -eq '"') {
            # The tokenizer has already checked the escape syntax.
            $key = [regex]::Unescape($text)
            if ($key -cin @('"version"', '"off"')) {
                if ($seen.ContainsKey($key)) { throw 'Duplicate preference key.' }
                $seen[$key] = $true
            }
        }
        $previous = $text
    }
}

function Read-OpenJson ([string] $File, [switch] $RejectDuplicatePreferenceKeys) {
    $utf8 = [Text.UTF8Encoding]::new($false, $true)
    $json = $utf8.GetString([IO.File]::ReadAllBytes($File))
    # ConvertFrom-Json can accept syntax outside JSON, such as trailing commas.
    $token = '\G(?:[ \t\r\n]+|"(?:[^"\\\x00-\x1f]|\\(?:["\\/bfnrt]|u[0-9a-fA-F]{4}))*"|[{}\[\]:]|,(?![ \t\r\n]*[}\]])|(?:true|false|null|-?(?:0|[1-9][0-9]*)(?:\.[0-9]+)?(?:[eE][+-]?[0-9]+)?)(?![ \t\r\n]*:))'
    $tokens = [regex]::Matches($json, $token)
    if ($json -cnotmatch '\A[ \t\r\n]*\{' -or $tokens.Count -eq 0 -or
        ($tokens[$tokens.Count - 1].Index + $tokens[$tokens.Count - 1].Length) -ne $json.Length) {
        throw 'Invalid JSON.'
    }
    # ConvertFrom-Json keeps only the last value for an exact duplicate key.
    if ($RejectDuplicatePreferenceKeys) { Assert-UniqueOpenPreferenceKeys $tokens }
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
$readFailure = $null
$entryFound = $false
try {
    # Probe the entry itself so a failed read of an existing link is not treated as missing.
    [void] [IO.File]::GetAttributes($preferences)
    $entryFound = $true
    $record = Read-OpenJson $preferences -RejectDuplicatePreferenceKeys
    $versionField = Get-OpenField $record 'version'
    if ($versionField -and (($versionField.Value -isnot [int] -and $versionField.Value -isnot [long]) -or $versionField.Value -ne 1)) {
        $readFailure = 'version'
    } else {
        $saved = (Get-OpenField $record 'off').Value
        if ($versionField -and $saved -is [array] -and !@($saved | Where-Object { $_ -isnot [string] }).Count) {
            $off = $saved
        } else { $readFailure = 'unreadable' }
    }
} catch {
    if ($entryFound -or $_.Exception.GetBaseException() -isnot [IO.FileNotFoundException]) {
        $readFailure = 'unreadable'
    }
}

if ($requested) {
    if ($readFailure -eq 'version') {
        [Console]::Error.WriteLine('Update the Context Raven plugin to change file-opening settings.')
        exit 1
    }
    if ($readFailure -eq 'unreadable') {
        [Console]::Error.WriteLine("Could not read file-opening settings. Remove $preferences to reset them.")
        exit 1
    }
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
        # A same-volume rename replaces the directory entry without deleting it first.
        # Only MOVEFILE_REPLACE_EXISTING is enabled, so cross-volume copy is unavailable.
        if (!('ContextRaven.PreferenceFile' -as [type])) {
            Add-Type -Namespace ContextRaven -Name PreferenceFile -ErrorAction Stop -MemberDefinition @'
[DllImport("kernel32.dll", CharSet = CharSet.Unicode, ExactSpelling = true)]
public static extern bool MoveFileExW(string source, string destination, uint flags);
'@
        }
        if (![ContextRaven.PreferenceFile]::MoveFileExW($temp, $preferences, 1)) { throw 'Rename failed.' }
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
