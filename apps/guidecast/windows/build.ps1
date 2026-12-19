#Requires -Version 7.2
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Remove-Item Env:XTREAM_BASE_URL, Env:XTREAM_USERNAME, Env:XTREAM_PASSWORD -ErrorAction SilentlyContinue

if (-not $IsWindows -or [Runtime.InteropServices.RuntimeInformation]::OSArchitecture -ne 'X64' -or
    [Runtime.InteropServices.RuntimeInformation]::ProcessArchitecture -ne 'X64') {
    throw 'Build with x64 PowerShell on Windows x64.'
}

$AppRoot = Split-Path -Parent $PSScriptRoot
$RepoRoot = (Resolve-Path -LiteralPath "$AppRoot/../..").Path
$Runner = Join-Path $AppRoot 'build/windows/x64/runner/Release'
$Version = (Get-Content -LiteralPath "$PSScriptRoot/version.txt" -Raw).Trim()
$ParsedVersion = [regex]::Match($Version, '^((?:0|[1-9][0-9]{0,4})\.(?:0|[1-9][0-9]{0,4})\.(?:0|[1-9][0-9]{0,4}))\+([1-9][0-9]{0,4})$')
if (-not $ParsedVersion.Success) {
    throw 'Expected a numeric Flutter version and build number.'
}
$NamePart = $ParsedVersion.Groups[1].Value
$NumberPart = $ParsedVersion.Groups[2].Value
$FileVersion = "$NamePart.$NumberPart"
foreach ($part in $FileVersion.Split('.')) {
    if ([int]$part -gt 65535) { throw 'Win32 version field out of range.' }
}

function Assert-GuidecastX64([string]$Path) {
    $reader = [IO.BinaryReader]::new([IO.File]::OpenRead($Path))
    try {
        if ($reader.ReadUInt16() -ne 0x5a4d) { throw 'Missing DOS header.' }
        $reader.BaseStream.Position = 0x3c
        $reader.BaseStream.Position = $reader.ReadUInt32()
        if ($reader.ReadUInt32() -ne 0x4550 -or $reader.ReadUInt16() -ne 0x8664) {
            throw 'Expected an AMD64 PE binary.'
        }
    } finally {
        $reader.Dispose()
    }
}

function Assert-GuidecastUnsigned([string]$Path) {
    if ((Get-AuthenticodeSignature -LiteralPath $Path).Status -ne 'NotSigned') {
        throw 'Unexpected signature status. This process is for unsigned builds only.'
    }
}

$RuntimeFiles = @(
    'guidecast.exe', 'flutter_windows.dll', 'guidecast_credentials.dll', 'sqlite3.dll',
    'msvcp140.dll', 'vcruntime140.dll', 'vcruntime140_1.dll'
)

function Build-GuidecastHost {
    Push-Location -LiteralPath $AppRoot
    try {
        flutter build windows --release --no-pub --target=lib/main_windows.dart "--build-name=$NamePart" "--build-number=$NumberPart"
        if ($LASTEXITCODE -ne 0) { throw 'Flutter Windows build failed.' }
    } finally {
        Pop-Location
    }
    foreach ($name in $RuntimeFiles) { Assert-GuidecastX64 "$Runner/$name" }
    foreach ($asset in 'app.so', 'icudtl.dat', 'flutter_assets/AssetManifest.bin') {
        if (-not (Test-Path -LiteralPath "$Runner/data/$asset" -PathType Leaf)) {
            throw 'Windows application assets incomplete.'
        }
    }
    $binary = Get-Item -LiteralPath "$Runner/guidecast.exe"
    if ($binary.VersionInfo.FileVersionRaw -ne [version]$FileVersion) { throw 'Runner version mismatch.' }
    Assert-GuidecastUnsigned $binary.FullName
}
