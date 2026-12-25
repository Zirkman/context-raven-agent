# CONTEXT_RAVEN_MIRROR overrides the mirror location for tests only.

function Set-RavenAppMarker ([ValidateSet('Present', 'Write', 'Remove')] [string] $Action) {
    if (!$env:APPDATA) {
        if ($Action -eq 'Present') { return $false }
        return
    }
    $marker = Join-Path $env:APPDATA 'context-raven-agent\app-installed'
    if ($Action -eq 'Present') { return [IO.File]::Exists($marker) }
    try {
        if ($Action -eq 'Remove') { [IO.File]::Delete($marker) }
        else {
            [void] [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($marker))
            [IO.File]::WriteAllText($marker, '')
        }
    } catch { }
}

function Initialize-RavenNativePaths {
    if ('ContextRaven.NativePaths' -as [type]) { return }
    Add-Type -ErrorAction Stop -TypeDefinition @'
using System;
using System.ComponentModel;
using System.Runtime.InteropServices;
using System.Text;
using Microsoft.Win32.SafeHandles;

namespace ContextRaven {
    public static class NativePaths {
        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        private static extern SafeFileHandle CreateFile(
            string path, uint access, uint share, IntPtr security, uint disposition,
            uint flags, IntPtr template);

        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        private static extern uint GetFinalPathNameByHandle(
            SafeFileHandle file, StringBuilder path, uint length, uint flags);

        [DllImport("shlwapi.dll", CharSet = CharSet.Unicode)]
        private static extern int AssocQueryString(
            uint flags, uint kind, string association, string extra, StringBuilder path, ref uint length);

        public static string FinalDirectory(string path) {
            // Access 0 and share read/write/delete let us inspect an open directory.
            using (SafeFileHandle handle = CreateFile(path, 0, 7, IntPtr.Zero, 3, 0x02000000, IntPtr.Zero)) {
                if (handle.IsInvalid) throw new Win32Exception();
                StringBuilder result = new StringBuilder(512);
                uint length = GetFinalPathNameByHandle(handle, result, (uint)result.Capacity, 0);
                if (length >= result.Capacity) {
                    result = new StringBuilder(checked((int)length + 1));
                    length = GetFinalPathNameByHandle(handle, result, (uint)result.Capacity, 0);
                }
                if (length == 0 || length >= result.Capacity) throw new Win32Exception();
                string final = result.ToString();
                if (final.StartsWith(@"\\?\UNC\", StringComparison.OrdinalIgnoreCase))
                    return @"\\" + final.Substring(8);
                if (final.StartsWith(@"\\?\", StringComparison.Ordinal))
                    return final.Substring(4);
                return final;
            }
        }

        public static string AssociatedExecutable(string extension) {
            // ASSOCSTR_EXECUTABLE selects the executable for the shell's default open action.
            uint length = 0;
            AssocQueryString(0, 2, extension, null, null, ref length);
            if (length == 0) return null;
            StringBuilder result = new StringBuilder(checked((int)length));
            return AssocQueryString(0, 2, extension, null, result, ref length) == 0 ? result.ToString() : null;
        }
    }
}
'@
}

function Get-RavenDirectory ([string] $Path) {
    $directory = Get-Item -LiteralPath $Path -Force -ErrorAction Stop
    if ($directory -isnot [IO.DirectoryInfo]) { throw 'Use an existing directory.' }
    Initialize-RavenNativePaths
    $final = [ContextRaven.NativePaths]::FinalDirectory($directory.FullName)
    if ($final -match '[\r\n]') { throw 'Use a single-line directory path.' }
    if ($final -eq [IO.Path]::GetPathRoot($final)) { return $final }
    return $final.TrimEnd('\')
}

function Get-RavenProtocol {
    foreach ($key in @('HKCU:\Software\Classes\contextraven', 'Registry::HKEY_CLASSES_ROOT\contextraven')) {
        if (Test-Path -LiteralPath $key -ErrorAction SilentlyContinue) { return $key }
    }
}

function Get-RavenExecutable {
    $key = Get-RavenProtocol
    if (!$key) { return }
    $command = Get-Item -LiteralPath "$key\shell\open\command" -ErrorAction SilentlyContinue
    if (!$command) { return }
    $value = [Environment]::ExpandEnvironmentVariables([string] $command.GetValue(''))
    if ($value -match '^\s*"([^"]+\.exe)"' -or $value -match '^\s*(.+?\.exe)(?:\s|$)') {
        $exe = $Matches[1]
        if ([IO.Path]::IsPathRooted($exe) -and (Test-Path -LiteralPath $exe -PathType Leaf)) { return $exe }
    }
}

function Get-RavenVersion {
    if (!(Get-RavenProtocol)) { return 'not installed' }
    $exe = Get-RavenExecutable
    if ($exe) {
        try {
            $version = [Diagnostics.FileVersionInfo]::GetVersionInfo($exe).ProductVersion
            if ($version) { return $version }
        } catch { }
    }
    return 'unknown'
}

function Get-RavenMirrorPath {
    if ($env:CONTEXT_RAVEN_MIRROR) { return $env:CONTEXT_RAVEN_MIRROR }
    if ($env:APPDATA) {
        return (Join-Path $env:APPDATA 'com.contextraven.desktop\watched-folders.json')
    }
}

# True when the script folder lies in the host's plugin cache, also through a link.
function Test-RavenPluginCache ([string] $ScriptDirectory, [string] $HostDirectory, [string] $DefaultName) {
    try {
        if (!$HostDirectory) { $HostDirectory = Join-Path $env:USERPROFILE $DefaultName }
        $cache = Get-RavenDirectory (Join-Path $HostDirectory 'plugins/cache')
        return (Get-RavenDirectory $ScriptDirectory).StartsWith($cache.TrimEnd('\') + '\', [StringComparison]::OrdinalIgnoreCase)
    } catch { return $false }
}

function Get-RavenSeenClient ([string] $ScriptDirectory) {
    # A Codex or Antigravity hook names its client, as in status.sh (raven_seen_client): both hosts
    # set PLUGIN_ROOT and CLAUDE_PLUGIN_ROOT, and Codex sets no thread ID before a session has one.
    if ($env:CONTEXT_RAVEN_SEEN_CLIENT -ceq 'codex') { return 'codex' }
    if ($env:CONTEXT_RAVEN_SEEN_CLIENT -ceq 'antigravity') { return 'antigravity' }
    if ($env:CLAUDE_PLUGIN_ROOT -and !$env:PLUGIN_ROOT) { return 'claude-code' }
    # A host shell also passes its variables to scripts in an ordinary checkout.
    # Only the installed copy counts: a marketplace clone lies beside the cache.
    if ($env:CODEX_THREAD_ID -and (Test-RavenPluginCache $ScriptDirectory $env:CODEX_HOME '.codex')) { return 'codex' }
    if ("$ScriptDirectory;${env:PLUGIN_ROOT}" -match '[\\/]\.gemini[\\/](config|antigravity-ide)[\\/]plugins[\\/]') {
        return 'antigravity'
    }
    if ($env:CLAUDECODE -and !$env:PLUGIN_ROOT -and (Test-RavenPluginCache $ScriptDirectory $env:CLAUDE_CONFIG_DIR '.claude')) { return 'claude-code' }
    return 'unknown'
}

function Invoke-RavenGitQuery ([string] $Git, [string] $Directory, [string] $Arguments) {
    $start = [Diagnostics.ProcessStartInfo]::new($Git, $Arguments)
    $start.WorkingDirectory = $Directory
    # Inherited Git variables name another repository than the session's folder.
    foreach ($name in 'GIT_DIR', 'GIT_WORK_TREE', 'GIT_COMMON_DIR') { $start.EnvironmentVariables.Remove($name) }
    $start.UseShellExecute = $false
    $start.CreateNoWindow = $true
    $start.RedirectStandardOutput = $true
    $start.RedirectStandardError = $true
    # Git emits UTF-8 paths, even when PowerShell 5.1's console uses a legacy code page.
    $start.StandardOutputEncoding = [Text.Encoding]::UTF8
    $process = [Diagnostics.Process]::Start($start)
    try {
        $errors = $process.StandardError.ReadToEndAsync()
        $output = $process.StandardOutput.ReadToEnd()
        $process.WaitForExit()
        [void] $errors.GetAwaiter().GetResult()
        if ($process.ExitCode -eq 0) { return ($output -replace '\r?\n\z', '') }
    } finally { $process.Dispose() }
}

function Get-RavenGitRoot {
    $location = Get-Location
    if ($location.Provider.Name -ne 'FileSystem') { return }
    $git = Get-Command git.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if (!$git) { return }
    $directory = $location.ProviderPath
    $root = Invoke-RavenGitQuery $git.Source $directory 'rev-parse --show-toplevel'
    if (!$root) { return }
    # Git and the directory resolver start from the same PowerShell location.
    $dirs = Invoke-RavenGitQuery $git.Source $directory 'rev-parse --git-dir --git-common-dir'
    if (!$dirs) { return }
    $gitDir, $commonDir = $dirs -split '\r?\n'
    $gitDir = Get-RavenDirectory $gitDir
    $commonDir = Get-RavenDirectory $commonDir
    if ($gitDir -cne $commonDir) {
        $bare = Invoke-RavenGitQuery $git.Source $commonDir '--git-dir=. rev-parse --is-bare-repository'
        if ($bare -cne 'false') { return }
        $root = [IO.Path]::GetDirectoryName($commonDir)
    }
    if ($root) { Get-RavenDirectory $root }
}

function Write-RavenSeenFile ([string] $Directory, [string] $Name, [hashtable] $Record) {
    $tempFile = $null
    try {
        $json = $Record | ConvertTo-Json -Compress -ErrorAction Stop
        [void] [IO.Directory]::CreateDirectory($Directory)
        $file = Join-Path $Directory "$Name.json"
        $staged = Join-Path $Directory ('.seen.' + [Guid]::NewGuid().ToString())
        $stream = [IO.File]::Open($staged, [IO.FileMode]::CreateNew)
        $tempFile = $staged
        $stream.Dispose()
        $acl = [Security.AccessControl.FileSecurity]::new()
        $acl.SetAccessRuleProtection($true, $false)
        $user = [Security.Principal.WindowsIdentity]::GetCurrent().User
        $acl.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new($user, 'FullControl', 'Allow'))
        Set-Acl -LiteralPath $tempFile -AclObject $acl -ErrorAction Stop
        [IO.File]::WriteAllText($tempFile, $json)
        if ([IO.File].GetMethod('Move', [type[]] @([string], [string], [bool]))) {
            [IO.File]::Move($tempFile, $file, $true)
        } else {
            # Windows PowerShell 5.1 uses MoveFileEx via VisualBasic to preserve the staged ACL.
            Add-Type -AssemblyName Microsoft.VisualBasic -ErrorAction Stop
            [Microsoft.VisualBasic.FileIO.FileSystem]::MoveFile($tempFile, $file, $true)
        }
    } catch { }
    finally {
        if ($tempFile) { try { [IO.File]::Delete($tempFile) } catch { } }
    }
}

function Get-RavenPluginVersion ([string] $ScriptDirectory, [string] $Client) {
    try {
        $plugin = Join-Path $ScriptDirectory '../../..'
        $paths = switch ($Client) {
            'codex' { '.codex-plugin/plugin.json'; '.claude-plugin/plugin.json' }
            'antigravity' { '.antigravity-plugin/plugin.json'; 'plugin.json' }
            default { '.claude-plugin/plugin.json'; '.codex-plugin/plugin.json' }
        }
        $manifest = Join-Path $plugin $paths[0]
        if (![IO.File]::Exists($manifest)) { $manifest = Join-Path $plugin $paths[1] }
        $version = ([IO.File]::ReadAllText($manifest) | ConvertFrom-Json -ErrorAction Stop).version
        if ($version -isnot [string] -or $version -cnotmatch '\A\d+\.\d+\.\d+([-+][A-Za-z0-9.+-]+)?\z') { return }
        return $version
    } catch { }
}

# True when a prompt must write the agent record. It never lowers the version (status.sh keep_agent).
function Test-RavenAgentRecordDue ([string] $File, [string] $Client, [string] $Version, [long] $Now) {
    try {
        if ([IO.FileInfo]::new($File).Length -gt 16384) { return $true }
        $record = [IO.File]::ReadAllText($File) | ConvertFrom-Json -ErrorAction Stop
        $recorded = $record.pluginVersion
        $seen = $record.lastSeen
        if ($record.client -isnot [string] -or $record.client -cne $Client) { return $true }
        if ($recorded -isnot [string] -or [string]::IsNullOrWhiteSpace($recorded) -or $recorded.Length -gt 128) { return $true }
        if (($seen -isnot [int] -and $seen -isnot [long]) -or $seen -le 0) { return $true }
        if ($null -ne $record.projectRoot -and $record.projectRoot -isnot [string]) { return $true }
        if ($recorded -cne $Version) {
            $plain = '\A[0-9]+\.[0-9]+\.[0-9]+\z'
            if ($recorded -cnotmatch $plain -or $Version -cnotmatch $plain) { return $false }
            $left = $recorded.Split('.')
            $right = $Version.Split('.')
            foreach ($i in 0..2) {
                if ([double] $left[$i] -ne [double] $right[$i]) { return [double] $left[$i] -lt [double] $right[$i] }
            }
        }
        return $seen -lt ($Now - 3600000) -or $seen -gt $Now
    } catch { return $true }
}

function Write-RavenSeen ([string] $ScriptDirectory, [switch] $Prompt) {
    try {
        $mirror = Get-RavenMirrorPath
        if (!$mirror) { return }
        $mirror = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($mirror)
        $dataDirectory = [IO.Path]::GetDirectoryName($mirror)
        if ($Prompt -and ![IO.Directory]::Exists($dataDirectory)) { return }
        $client = Get-RavenSeenClient $ScriptDirectory
        $version = Get-RavenPluginVersion $ScriptDirectory $client
        if (!$version) { return }
        $projectRoot = $null
        # Outside a Git repository Get-RavenGitRoot returns nothing (AutomationNull), which Windows
        # PowerShell 5.1 writes as {} in ConvertTo-Json; the app reads projectRoot as a string or null.
        try { $root = Get-RavenGitRoot; if ($root) { $projectRoot = [string] $root } } catch { }
        $lastSeen = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
        $agents = Join-Path $dataDirectory 'agents'
        if (!$Prompt -or (Test-RavenAgentRecordDue (Join-Path $agents "$client.json") $client $version $lastSeen)) {
            Write-RavenSeenFile $agents $client @{
                client = $client
                pluginVersion = $version
                lastSeen = $lastSeen
                projectRoot = $projectRoot
            }
        }
        if ($projectRoot) {
            $hash = [Security.Cryptography.SHA256]::Create()
            try {
                $id = [BitConverter]::ToString($hash.ComputeHash([Text.Encoding]::UTF8.GetBytes($projectRoot))).Replace('-', '')
            } finally { $hash.Dispose() }
            if ($Prompt) {
                $file = Join-Path $dataDirectory "activity/$id.json"
                if ([IO.File]::Exists($file) -and [IO.FileInfo]::new($file).Length -le 16384) {
                    try {
                        $previous = ([IO.File]::ReadAllText($file) | ConvertFrom-Json -ErrorAction Stop).lastSeen
                        if ($previous -is [long] -and $previous -ge ($lastSeen - 3600000) -and $previous -le $lastSeen) { return }
                    } catch { }
                }
            }
            Write-RavenSeenFile (Join-Path $dataDirectory 'activity') $id @{
                projectRoot = $projectRoot
                lastSeen = $lastSeen
                client = $client
            }
        }
    } catch { }
}

function Get-RavenFolderStatus ([string] $Directory, [switch] $Cached) {
    if (!(Get-RavenExecutable)) {
        Set-RavenAppMarker Remove
        return @{ Status = 'app-missing'; Root = ''; Message = 'Context Raven was not found. Download it at https://www.contextraven.com/download' }
    }
    if (!$Cached -or !(Set-RavenAppMarker Present)) {
        Set-RavenAppMarker Write
    }
    $unknown = @{ Status = 'unknown'; Root = ''; Message = 'Start Context Raven to make the watched-folders list available.' }
    $mirrorPath = Get-RavenMirrorPath
    if (!$mirrorPath -or !(Test-Path -LiteralPath $mirrorPath -PathType Leaf)) { return $unknown }
    try {
        $mirror = Get-Content -LiteralPath $mirrorPath -Raw -Encoding UTF8 -ErrorAction Stop |
            ConvertFrom-Json -ErrorAction Stop
    } catch { return $unknown }
    if ($mirror.version -ne 1 -or $mirror.folders -isnot [array]) { return $unknown }
    $comparison = [StringComparison]::OrdinalIgnoreCase
    $exact = ''
    $inside = ''
    foreach ($folder in $mirror.folders) {
        $root = $folder.path
        if ($root -isnot [string] -or $root -notmatch '^(?:[A-Za-z]:\\|\\\\)') { return $unknown }
        $inactive = $folder.PSObject.Properties['inactive']
        if ($inactive -and $inactive.Name -ceq 'inactive' -and $inactive.Value -is [bool] -and $inactive.Value) { continue }
        if ([string]::Equals($Directory, $root, $comparison)) { $exact = $root }
        $prefix = $root.TrimEnd('\') + '\'
        if ($Directory.StartsWith($prefix, $comparison) -and $root.Length -gt $inside.Length) { $inside = $root }
    }
    if ($exact) { return @{ Status = 'watched'; Root = $exact; Message = 'This folder is watched.' } }
    if ($inside) { return @{ Status = 'inside'; Root = $inside; Message = "This folder is inside the watched folder $inside." } }
    return @{ Status = 'not-watched'; Root = ''; Message = 'This folder is not watched.' }
}

# The desktop commands dot-source these functions.
if ($MyInvocation.InvocationName -eq '.') { return }

if ($args.Count -eq 1 -and $args[0] -ceq '--prompt') {
    Write-RavenSeen $PSScriptRoot -Prompt *> $null
    exit 0
}
Write-RavenSeen $PSScriptRoot *> $null
if ($args.Count -eq 1 -and $args[0] -ceq '--session-start') { exit 0 }

if ($args.Count -eq 1 -and $args[0] -eq '--help') {
    'Usage: status.ps1 [--cached] [directory]'
    exit 0
}
$cached = $args.Count -gt 0 -and $args[0] -eq '--cached'
$directoryIndex = [int] $cached
try {
    if ($args.Count -gt $directoryIndex + 1) { throw 'Use one directory.' }
    $directory = if ($args.Count -gt $directoryIndex) { Get-RavenDirectory $args[$directoryIndex] } else { Get-RavenDirectory '.' }
} catch {
    'status=unknown root='
    'Use an existing directory with a single-line path.'
    exit 2
}
$status = Get-RavenFolderStatus $directory -Cached:$cached
"status=$($status.Status) root=$($status.Root)"
$status.Message
