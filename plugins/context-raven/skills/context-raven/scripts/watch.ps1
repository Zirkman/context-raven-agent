. "$PSScriptRoot/status.ps1"
Write-RavenSeen $PSScriptRoot *> $null

$directoryArg = '.'
$hasDirectory = $false
$reveal = $false
$printUrl = $false
$literal = $false
foreach ($argument in $args) {
    if (!$literal) {
        switch ($argument) {
            '--help' { 'Usage: watch.ps1 [--reveal] [--print-url] [directory]'; exit 0 }
            '--reveal' { $reveal = $true }
            '--print-url' { $printUrl = $true }
            '--' { $literal = $true }
            default {
                if ($argument.StartsWith('-') -or $hasDirectory) {
                    [Console]::Error.WriteLine('Use one directory and supported options. See --help.')
                    exit 2
                }
                $directoryArg = $argument
                $hasDirectory = $true
            }
        }
    } else {
        if ($hasDirectory) { [Console]::Error.WriteLine('Use one directory.'); exit 2 }
        $directoryArg = $argument
        $hasDirectory = $true
    }
}
try {
    $directory = Get-RavenDirectory $directoryArg
    $root = [IO.Path]::GetPathRoot($directory)
    if ($directory.StartsWith('\\') -or $directory -eq $root -or
        [IO.DriveInfo]::new($root).DriveType -eq [IO.DriveType]::Network) {
        throw 'Choose a local folder below the drive root.'
    }
    $homeDir = Get-RavenDirectory $HOME
    if ($directory -eq $homeDir) { throw 'Choose a folder other than the home folder itself.' }
} catch {
    [Console]::Error.WriteLine($_.Exception.Message)
    exit 2
}

$status = Get-RavenFolderStatus $directory -Cached
if (!$reveal -and $status.Status -in @('watched', 'inside')) {
    $status.Message
    exit 0
}

# Encode bytes explicitly to keep the unreserved set consistent in PowerShell 5.1 and 7.
$encoded = [Text.StringBuilder]::new()
foreach ($byte in [Text.Encoding]::UTF8.GetBytes($directory)) {
    $character = [char] $byte
    if ($character -cmatch '^[A-Za-z0-9._~-]$') { [void] $encoded.Append($character) }
    else { [void] $encoded.Append(('%{0:X2}' -f $byte)) }
}
$url = 'contextraven://watch?path=' + $encoded.ToString()
if ($printUrl) { if ($reveal) { $url += '&reveal=1' }; $url; exit 0 }

$requestFile = $null
if ($status.Status -notin @('app-missing', 'watched', 'inside')) {
    $tempFile = $null
    try {
        $mirrorPath = Get-RavenMirrorPath
        if ($mirrorPath) {
            $mirrorPath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($mirrorPath)
            $requests = Join-Path ([IO.Path]::GetDirectoryName($mirrorPath)) 'watch-requests'
            [void] [IO.Directory]::CreateDirectory($requests)
            $uuid = [Guid]::NewGuid().ToString()
            $destination = Join-Path $requests "$uuid.json"
            $tempFile = Join-Path $requests ".$uuid.tmp"
            $json = @{
                path = $directory
                createdAt = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
            } | ConvertTo-Json -Compress -ErrorAction Stop
            [IO.File]::WriteAllText($tempFile, $json)
            [IO.File]::Move($tempFile, $destination)
            $requestFile = $destination
            $url += "&request=$uuid"
        }
    } catch {
        if ($tempFile) { try { [IO.File]::Delete($tempFile) } catch { } }
    }
}
if ($reveal) { $url += '&reveal=1' }
# Start-Process has no URL equivalent of macOS open -g; the app handles silent requests.
try { Start-Process -FilePath $url -ErrorAction Stop }
catch {
    $handoffError = $_.Exception.Message
    if ($requestFile) { try { [IO.File]::Delete($requestFile) } catch { } }
    Set-RavenAppMarker Remove
    [Console]::Error.WriteLine($handoffError)
    exit 1
}
'Sent the folder to Context Raven.'
