. "$PSScriptRoot/status.ps1"
Write-RavenSeen $PSScriptRoot *> $null

function Stop-RavenInput ([string] $ErrorMessage) {
    [Console]::Error.WriteLine($ErrorMessage)
    exit 2
}

function Quote-RavenProcessArgument ([string] $Value) {
    # Double backslashes before quotes and the closing delimiter for Windows argv parsing.
    return '"' + ($Value -replace '(\\*)"', '$1$1\"' -replace '(\\+)$', '$1$1') + '"'
}

$endpoint = 'https://api.contextraven.com/api/feedback'
$message = ''
$email = ''
$confirmed = $false
$images = [Collections.Generic.List[string]]::new()
$imageArgs = [Collections.Generic.List[string]]::new()
$totalBytes = 0L
$mimeTypes = @{ '.png' = 'image/png'; '.jpg' = 'image/jpeg'; '.jpeg' = 'image/jpeg'; '.webp' = 'image/webp'; '.gif' = 'image/gif' }
for ($i = 0; $i -lt $args.Count; $i++) {
    $option = $args[$i]
    if ($option -eq '--help') {
        'Usage: feedback.ps1 --message <text> --email <address> [--image <file>]... [--yes]'
        exit 0
    }
    if ($option -eq '--yes') { $confirmed = $true; continue }
    if ($option -notin @('--message', '--email', '--image', '--endpoint')) {
        Stop-RavenInput 'Use supported options. See --help.'
    }
    $i++
    if ($i -ge $args.Count) { Stop-RavenInput "Missing value for $option." }
    $value = [string] $args[$i]
    switch ($option) {
        '--message' { $message = $value }
        '--email' { $email = $value }
        '--endpoint' { $endpoint = $value } # Test-only override.
        '--image' {
            try { $file = Get-Item -LiteralPath $value -Force -ErrorAction Stop }
            catch { Stop-RavenInput "Image is not readable: $value" }
            if ($file -isnot [IO.FileInfo]) { Stop-RavenInput "Image is not readable: $value" }
            $mime = $mimeTypes[$file.Extension]
            if (!$mime) { Stop-RavenInput "Use a PNG, JPEG, WebP or GIF image: $value" }
            $totalBytes += $file.Length
            if ($images.Count -ge 10 -or $totalBytes -gt 10485760) {
                Stop-RavenInput 'Use at most 10 images and 10 MB in total.'
            }
            $images.Add("$($file.FullName) ($mime)")
            $curlPath = $file.FullName.Replace('\', '\\').Replace('"', '\"')
            $imageArgs.Add('--form')
            $imageArgs.Add(('images=@"{0}";type={1}' -f $curlPath, $mime))
        }
    }
}
$length = [regex]::Matches($message, '[\uD800-\uDBFF][\uDC00-\uDFFF]|[\s\S]').Count
if ($length -lt 1 -or $length -gt 4000) { Stop-RavenInput 'Use a message of 1 to 4000 characters.' }
if (!$email) { Stop-RavenInput 'Supply your reply-to email address.' }
$version = Get-RavenVersion
try { $platform = (Get-CimInstance Win32_OperatingSystem -ErrorAction Stop).Caption }
catch { $platform = [Environment]::OSVersion.VersionString }
$client = Get-RavenSeenClient $PSScriptRoot
$pluginVersion = Get-RavenPluginVersion $PSScriptRoot $client
if (!$pluginVersion) { $pluginVersion = 'unknown' }
$plugin = "$pluginVersion $([char]0x00B7) $client"

if (!$confirmed) {
    'Message:'
    $message
    "Email: $email"
    "Version: $version"
    "Platform: $platform"
    "Plugin: $plugin"
    if ($images.Count) { 'Images:'; $images.ToArray() } else { 'Images: none' }
    exit 3
}

$curlArgs = @('-q', '--silent', '--show-error', '--connect-timeout', '10', '--max-time', '60', '--retry', '0',
    '--noproxy', 'localhost,127.0.0.1,::1', '--write-out', '\n%{http_code}',
    '--form-string', "message=$message", '--form-string', "email=$email",
    '--form-string', "version=$version", '--form-string', "platform=$platform",
    '--form-string', "plugin=$plugin") +
    $imageArgs.ToArray() + @('--url', $endpoint)
$process = [Diagnostics.Process]::new()
try {
    $process.StartInfo.FileName = (Get-Command curl.exe -CommandType Application -ErrorAction Stop).Source
    $process.StartInfo.Arguments = ($curlArgs | ForEach-Object { Quote-RavenProcessArgument $_ }) -join ' '
    $process.StartInfo.UseShellExecute = $false
    $process.StartInfo.RedirectStandardOutput = $true
    $process.StartInfo.StandardOutputEncoding = [Text.Encoding]::UTF8
    [void] $process.Start()
    $response = $process.StandardOutput.ReadToEnd()
    $process.WaitForExit()
    $curlExit = $process.ExitCode
} catch {
    [Console]::Error.WriteLine($_.Exception.Message)
    exit 1
} finally { $process.Dispose() }

$parts = $response -split '\r?\n(?=[0-9]{3}$)'
$httpStatus = if ($parts.Count -eq 2) { $parts[1] } else { '000' }
"HTTP $httpStatus"
if ($curlExit -ne 0) {
    'Could not complete the feedback request.'
    exit 1
}
try { $body = ConvertFrom-Json -InputObject $parts[0] -ErrorAction Stop }
catch { $body = $null }
if ($body.message -is [string] -and $body.message) { $body.message }
switch ($httpStatus) {
    '200' {
        if ($body.success -is [bool] -and $body.success) {
            if (!$body.message) { 'Feedback sent.' }
            exit 0
        }
    }
    { $_ -in @('429', '503') } { 'Please try again later.' }
}
exit 1
