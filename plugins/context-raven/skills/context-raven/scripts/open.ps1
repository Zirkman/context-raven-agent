. "$PSScriptRoot/status.ps1"
Write-RavenSeen $PSScriptRoot *> $null

if ($args.Count -eq 1 -and $args[0] -eq '--help') { 'Usage: open.ps1 <file>'; exit 0 }
try {
    if ($args.Count -ne 1) { throw 'Use one existing file.' }
    $file = Get-Item -LiteralPath $args[0] -Force -ErrorAction Stop
    if ($file -isnot [IO.FileInfo]) { throw 'Use one existing file.' }
} catch {
    [Console]::Error.WriteLine('Use one existing file.')
    exit 2
}
try {
    $exe = Get-RavenExecutable
    if ($exe) {
        Start-Process -FilePath $exe -ArgumentList ('"{0}"' -f $file.FullName) -ErrorAction Stop
    } else {
        if (!$file.Extension) { throw 'Context Raven is not the default app for this file type.' }
        Initialize-RavenNativePaths
        $handler = [ContextRaven.NativePaths]::AssociatedExecutable($file.Extension)
        if (!$handler -or [Diagnostics.FileVersionInfo]::GetVersionInfo($handler).ProductName -ne 'Context Raven') {
            throw 'Context Raven is not the default app for this file type.'
        }
        Start-Process -FilePath $file.FullName -ErrorAction Stop
    }
} catch {
    Set-RavenAppMarker Remove
    [Console]::Error.WriteLine($_.Exception.Message)
    exit 1
}
