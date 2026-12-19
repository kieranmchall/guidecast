#Requires -Version 7.2
# These helpers also run with synthetic files in test/packaging.ps1.
# Trusted local inputs only. Hash the same locked file from which the five
# entries are copied. Never extract archive-provided paths or run its code.
function Expand-GuidecastMedia([string]$MediaArchive, [string]$MediaSha256, [string]$Destination) {
    $allowed = @(
        'libmpv-2.dll', 'NOTICES.txt', 'include/mpv/client.h',
        'include/mpv/render.h', 'include/mpv/stream_cb.h'
    )
    $inputStream = [IO.File]::OpenRead((Resolve-Path -LiteralPath $MediaArchive).Path)
    try {
        if ((Get-FileHash -Algorithm SHA256 -InputStream $inputStream).Hash -ne $MediaSha256) {
            throw 'Media archive SHA-256 mismatch.'
        }
        $inputStream.Position = 0
        $zip = [IO.Compression.ZipArchive]::new($inputStream, [IO.Compression.ZipArchiveMode]::Read)
        try {
            if ($zip.Entries.Count -ne $allowed.Count) { throw 'Unexpected media archive contents.' }
            $null = [IO.Directory]::CreateDirectory("$Destination/include/mpv")
            foreach ($name in $allowed) {
                $entry = $zip.GetEntry($name)
                if ($null -eq $entry -or $entry.Length -eq 0 -or $entry.Length -gt 512MB) {
                    throw 'Missing, empty or oversized media input.'
                }
                [IO.Compression.ZipFileExtensions]::ExtractToFile($entry, "$Destination/$name")
            }
        } finally {
            $zip.Dispose()
        }
    } finally {
        $inputStream.Dispose()
    }
    Assert-GuidecastX64 "$Destination/libmpv-2.dll"
}

# Use the same checked source declarations when generating the linker input
# and when validating the compiled DLL. Never load the module for inspection.
function Invoke-GuidecastExports(
    [string]$Bindings, [string]$Bridge, [string]$Definition, [string[]]$Table
) {
    $tool = "$RepoRoot/tool/windows_bridge_exports.dart"
    if ($PSBoundParameters.ContainsKey('Table')) {
        $Table | dart $tool $Bindings $Bridge $Definition --verify 2>$null
        if ($LASTEXITCODE -ne 0) { throw 'Windows media bridge exports do not match.' }
    } else {
        dart $tool $Bindings $Bridge $Definition 2>$null
        if ($LASTEXITCODE -ne 0) { throw 'Invalid Windows media bridge declarations.' }
    }
}

function Assert-GuidecastDecoderSymbols([string[]]$BridgeTable, [string[]]$DecoderTable) {
    if (!$DecoderTable) { throw 'Missing Windows decoder export table.' }
    $tool = "$RepoRoot/tool/windows_bridge_exports.dart"
    ($BridgeTable + '--decoder-exports--' + $DecoderTable) | dart $tool --verify-decoder 2>$null
    if ($LASTEXITCODE -ne 0) { throw 'Windows decoder exports do not match the media bridge imports.' }
}

# Flutter 3.50.3 emits bare Windows DLL names as absolute paths. Dart's
# absolute loader uses LOAD_WITH_ALTERED_SEARCH_PATH, which requires a full
# path. Rebind the two storage modules pinned by the runner. The player
# hook already requests a system lookup under the same restricted policy.
function Set-GuidecastAssetBindings([string]$Manifest) {
    try {
        # JsonObject uses ordinal keys, rejects duplicates on lookup and
        # preserves unrelated JSON values without PowerShell type coercions.
        $data = [Text.Json.Nodes.JsonNode]::Parse([IO.File]::ReadAllText($Manifest))
        $assets = $data['native-assets']['windows_x64'].AsObject()
        $player = $assets['package:player_mpv/src/engine.dart'].AsArray()
        if ($player.Count -ne 2 -or
            !$player[0].AsValue().ToString().Equals('system') -or
            !$player[1].AsValue().ToString().Equals('guidecast_mpv.dll')) {
            throw 'Unexpected binding.'
        }
    } catch {
        throw 'Cannot verify the Windows media bridge binding.'
    }
    try {
        $expected = @{
            'package:vault_platform/src/windows_records.dart' = 'guidecast_credentials.dll'
            'package:sqlite3/src/ffi/libsqlite3.g.dart' = 'sqlite3.dll'
        }
        foreach ($id in $expected.Keys) {
            $entry = $assets[$id].AsArray()
            if ($entry.Count -ne 2 -or
                !$entry[0].AsValue().ToString().Equals('absolute') -or
                !$entry[1].AsValue().ToString().Equals($expected[$id])) {
                throw 'Unexpected binding.'
            }
            $entry[0] = [Text.Json.Nodes.JsonNode]::Parse('"system"')
        }
        [IO.File]::WriteAllText($Manifest, $data.ToJsonString())
    } catch {
        throw 'Cannot bind the installed Windows storage libraries.'
    }
}

function Copy-GuidecastHost([string]$Runner, [string]$Stage) {
    if (Test-Path -LiteralPath $Stage) { throw 'Installer staging directory must be new.' }
    $null = [IO.Directory]::CreateDirectory($Stage)
    foreach ($name in $RuntimeFiles) {
        Assert-GuidecastX64 "$Runner/$name"
        Copy-Item -LiteralPath "$Runner/$name" -Destination $Stage
    }
    foreach ($name in 'msvcp140_1.dll', 'msvcp140_2.dll', 'msvcp140_atomic_wait.dll',
                      'msvcp140_codecvt_ids.dll', 'concrt140.dll') {
        if (Test-Path -LiteralPath "$Runner/$name" -PathType Leaf) {
            Assert-GuidecastX64 "$Runner/$name"
            Copy-Item -LiteralPath "$Runner/$name" -Destination $Stage
        }
    }
    $null = [IO.Directory]::CreateDirectory("$Stage/data")
    foreach ($asset in 'app.so', 'icudtl.dat', 'flutter_assets') {
        Copy-Item -LiteralPath "$Runner/data/$asset" -Destination "$Stage/data" -Recurse
    }
    Set-GuidecastAssetBindings "$Stage/data/flutter_assets/NativeAssetsManifest.json"
}

function Copy-GuidecastStage([string]$Runner, [string]$Media, [string]$Stage) {
    Copy-GuidecastHost $Runner $Stage
    Copy-Item -LiteralPath "$Media/NOTICES.txt" -Destination "$Stage/MEDIA-NOTICES.txt"
    Copy-Item -LiteralPath "$Media/libmpv-2.dll" -Destination $Stage
}

function Copy-GuidecastWithChecksum([string]$Source, [string]$Installer, [string]$Output) {
    $hash = (Get-FileHash -Algorithm SHA256 -LiteralPath "$Source/$Installer").Hash.ToLowerInvariant()
    Set-Content -LiteralPath "$Source/$Installer.sha256" -Value "$hash *$Installer" -Encoding ascii
    $null = [IO.Directory]::CreateDirectory($Output)
    Copy-Item -LiteralPath "$Source/$Installer","$Source/$Installer.sha256" -Destination $Output
    if ((Get-FileHash -Algorithm SHA256 -LiteralPath "$Output/$Installer").Hash -ne $hash) {
        throw 'Installer checksum mismatch after copy.'
    }
}

# Both private packaging and the disposable Windows host upgrade test use
# the same installer definition, version resource and checksum path.
function New-GuidecastInstaller(
    [string]$Compiler, [string]$Stage, [string]$Version, [string]$FileVersion,
    [string]$BuildDir, [string]$Output
) {
    $Stage = [IO.Path]::GetFullPath($Stage)
    $BuildDir = [IO.Path]::GetFullPath($BuildDir)
    $installer = "Guidecast-$Version-windows-x64-unsigned.exe"
    $null = [IO.Directory]::CreateDirectory($BuildDir)
    & $Compiler /Qp "/DStage=$Stage" "/DVersion=$Version" "/DFileVersion=$FileVersion" "/O$BuildDir" "$AppRoot/windows/installer.iss"
    if ($LASTEXITCODE -ne 0) { throw 'Installer compilation failed.' }
    Assert-GuidecastUnsigned "$BuildDir/$installer"
    if ((Get-Item -LiteralPath "$BuildDir/$installer").VersionInfo.FileVersionRaw -ne [version]$FileVersion) {
        throw 'Installer version mismatch.'
    }
    Copy-GuidecastWithChecksum $BuildDir $installer $Output
}

# Explicit Windows 10/11 inbox dependencies and API contracts. Never infer OS
# availability from PATH or System32 on a developer PC. Review new imports
# against the minimum supported Windows version before adding names here.
$WindowsInbox = @(
    'advapi32.dll', 'avrt.dll', 'bcrypt.dll', 'bcryptprimitives.dll',
    'cabinet.dll', 'cfgmgr32.dll', 'combase.dll', 'comctl32.dll', 'comdlg32.dll',
    'crypt32.dll', 'cryptbase.dll', 'd2d1.dll', 'd3d9.dll', 'd3d11.dll',
    'd3d12.dll', 'd3dcompiler_47.dll', 'dbghelp.dll', 'dinput8.dll', 'dnsapi.dll',
    'dsound.dll', 'dwmapi.dll', 'dwrite.dll', 'dxgi.dll', 'dxva2.dll',
    'gdi32.dll', 'gdiplus.dll', 'hid.dll', 'imm32.dll', 'iphlpapi.dll',
    'kernel32.dll', 'kernelbase.dll', 'ksuser.dll', 'mpr.dll', 'msimg32.dll',
    'msvcrt.dll', 'ncrypt.dll', 'netapi32.dll', 'normaliz.dll', 'ntdll.dll',
    'oleacc.dll', 'uiautomationcore.dll',
    'ole32.dll', 'oleaut32.dll', 'opengl32.dll', 'powrprof.dll', 'propsys.dll',
    'psapi.dll', 'rpcrt4.dll', 'secur32.dll', 'setupapi.dll', 'shell32.dll',
    'shcore.dll', 'shlwapi.dll', 'ucrtbase.dll', 'user32.dll', 'userenv.dll',
    'usp10.dll', 'uxtheme.dll', 'version.dll', 'winhttp.dll', 'wininet.dll',
    'winmm.dll', 'winspool.drv', 'wintrust.dll', 'ws2_32.dll', 'wtsapi32.dll',
    'xinput1_4.dll',
    'api-ms-win-core-file-l1-2-0.dll', 'api-ms-win-core-file-l2-1-0.dll',
    'api-ms-win-core-localization-l1-2-0.dll', 'api-ms-win-core-processthreads-l1-1-1.dll',
    # PathCch APIs are supported since Windows 8.
    'api-ms-win-core-path-l1-1-0.dll',
    'api-ms-win-core-synch-l1-2-0.dll', 'api-ms-win-core-timezone-l1-1-0.dll'
)
foreach ($contract in 'console', 'datetime', 'debug', 'errorhandling', 'file', 'handle',
         'heap', 'interlocked', 'libraryloader', 'memory', 'namedpipe', 'processenvironment',
         'processthreads', 'profile', 'rtlsupport', 'string', 'synch', 'sysinfo', 'util') {
    $WindowsInbox += "api-ms-win-core-$contract-l1-1-0.dll"
}
foreach ($contract in 'conio', 'convert', 'environment', 'filesystem', 'heap', 'locale',
         'math', 'multibyte', 'private', 'process', 'runtime', 'stdio', 'string', 'time', 'utility') {
    $WindowsInbox += "api-ms-win-crt-$contract-l1-1-0.dll"
}

function Assert-GuidecastImports([string]$Path, [string]$Stage, [string[]]$Table) {
    $imports = @(foreach ($line in $Table) {
        if ($line -notmatch '^\s*DLL Name\b') { continue }
        # GNU objdump prints a single space after the colon. Preserve any
        # additional whitespace as part of the imported name and reject it.
        $match = [regex]::Match($line, '(?i)^\s*DLL Name: ([a-z0-9][a-z0-9_.-]*\.(dll|drv))\z')
        if (-not $match.Success) { throw 'Invalid native import name.' }
        $match.Groups[1].Value
    })
    if ($imports.Count -eq 0) { throw 'No native import table.' }
    if ([IO.Path]::GetFileName($Path) -eq 'guidecast_mpv.dll' -and $imports -notcontains 'libmpv-2.dll') {
        throw 'Media bridge does not import the packaged decoder.'
    }
    foreach ($name in $imports) {
        if ($name -in $WindowsInbox) { continue }
        if (Test-Path -LiteralPath "$Stage/$name" -PathType Leaf) { continue }
        throw 'Unbundled native dependency.'
    }
}
