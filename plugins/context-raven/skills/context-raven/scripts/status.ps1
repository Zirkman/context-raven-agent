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
