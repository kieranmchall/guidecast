#Requires -Version 7.2
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$MediaArchive,
    [Parameter(Mandatory)][ValidatePattern('^[A-Fa-f0-9]{64}$')][string]$MediaSha256,
    [Parameter(Mandatory)][string]$MinGWBin,
    [Parameter(Mandatory)][string]$InnoCompiler
)
. "$PSScriptRoot/build.ps1"

# Trusted local inputs only. Hash the same locked file from which the five
# entries are copied. Never extract archive-provided paths or run its code.
function Expand-GuidecastMedia([string]$Destination) {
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

# Inspect imports without loading the decoder. Reject a non-system dependency
# that would work only because extra software is on the developer's PATH.
function Assert-GuidecastDependencies([string]$Path) {
    $table = & "$MinGWBin/objdump.exe" -p $Path
    if ($LASTEXITCODE -ne 0) { throw 'Cannot inspect native imports.' }
    $imports = @($table | ForEach-Object {
        if ($_ -match '^\s*DLL Name:\s*(\S+)\s*$') { $Matches[1] }
    })
    if ($imports.Count -eq 0) { throw 'No native import table.' }
    if ($Path.EndsWith('guidecast_mpv.dll') -and $imports -notcontains 'libmpv-2.dll') {
        throw 'Media bridge does not import the packaged decoder.'
    }
    foreach ($name in $imports) {
        if ($name -notmatch '^[a-z0-9_.-]+\.dll$') { throw 'Invalid import name.' }
        if ($name -match '^(api|ext)-ms-') { continue }
        if (Test-Path -LiteralPath "$Stage/$name" -PathType Leaf) { continue }
        if (Test-Path -LiteralPath "$([Environment]::SystemDirectory)/$name" -PathType Leaf) { continue }
        throw 'Unbundled native dependency.'
    }
}

$MinGWBin = (Resolve-Path -LiteralPath $MinGWBin).Path
$InnoCompiler = (Resolve-Path -LiteralPath $InnoCompiler).Path
$Work = "$AppRoot/build/windows/package-$([Guid]::NewGuid().ToString('N'))"
$Stage = "$Work/stage"
$Output = "$AppRoot/build/windows/installer"
$Installer = "Guidecast-$Version-windows-x64-unsigned.exe"
$null = [IO.Directory]::CreateDirectory($Stage)
try {
    Expand-GuidecastMedia "$Work/media"
    Build-GuidecastHost
    foreach ($name in $RuntimeFiles) {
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
    Copy-Item -LiteralPath "$Work/media/NOTICES.txt" -Destination "$Stage/MEDIA-NOTICES.txt"
    Copy-Item -LiteralPath "$Work/media/libmpv-2.dll" -Destination $Stage

    # Compile the repository bridge, preserving the private stream, allowlist
    # and redaction policy. Export only its Dart entry points.
    $bridge = "$RepoRoot/packages/shared/player/player_mpv/src/bridge.c"
    & "$MinGWBin/gcc.exe" -std=c11 -O2 -shared -static-libgcc -Wno-attributes "-I$Work/media/include" $bridge "$PSScriptRoot/exports.def" "$Stage/libmpv-2.dll" '-Wl,-Bstatic' -lwinpthread '-Wl,-Bdynamic' -o "$Stage/guidecast_mpv.dll"
    if ($LASTEXITCODE -ne 0) { throw 'Windows media bridge compilation failed.' }
    Assert-GuidecastX64 "$Stage/guidecast_mpv.dll"
    foreach ($binary in (Get-ChildItem -LiteralPath $Stage -File)) {
        if ($binary.Extension -in '.dll', '.exe') {
            Assert-GuidecastDependencies $binary.FullName
        }
    }

    $null = [IO.Directory]::CreateDirectory("$Work/output")
    & $InnoCompiler /Qp "/DStage=$Stage" "/DVersion=$Version" "/DFileVersion=$FileVersion" "/O$Work/output" "$PSScriptRoot/installer.iss"
    if ($LASTEXITCODE -ne 0) { throw 'Installer compilation failed.' }
    Assert-GuidecastUnsigned "$Work/output/$Installer"
    $hash = (Get-FileHash -Algorithm SHA256 -LiteralPath "$Work/output/$Installer").Hash.ToLowerInvariant()
    Set-Content -LiteralPath "$Work/output/$Installer.sha256" -Value "$hash *$Installer" -Encoding ascii
    $null = [IO.Directory]::CreateDirectory($Output)
    Copy-Item -LiteralPath "$Work/output/$Installer","$Work/output/$Installer.sha256" -Destination $Output
    if ((Get-FileHash -Algorithm SHA256 -LiteralPath "$Output/$Installer").Hash -ne $hash) {
        throw 'Installer checksum mismatch after copy.'
    }
    Write-Host "Built $Installer and its SHA-256 file. No signing or publication performed."
} finally {
    Remove-Item -LiteralPath $Work -Recurse -Force
}
