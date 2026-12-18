#Requires -Version 7.2
# No executable content, Inno compiler, provider, or installed decoder is used.
. "$PSScriptRoot/../build.ps1"
. "$PSScriptRoot/../packaging.ps1"

function Assert-Refused([string]$Expected, [scriptblock]$Operation) {
    try {
        & $Operation
    } catch {
        if ($_.Exception.Message -ceq $Expected) { return }
        throw
    }
    throw 'A negative packaging fixture was accepted.'
}

function New-FixtureArchive([string]$Path, [byte[]]$Header, [string]$Case) {
    $names = @('libmpv-2.dll', 'NOTICES.txt', 'include/mpv/client.h', 'include/mpv/render.h', 'include/mpv/stream_cb.h')
    if ($Case -eq 'extra') { $names += 'extra.dll' }
    if ($Case -eq 'traversal') { $names[4] = '../outside.h' }
    $zip = [IO.Compression.ZipFile]::Open($Path, [IO.Compression.ZipArchiveMode]::Create)
    try {
        foreach ($name in $names) {
            $stream = $zip.CreateEntry($name).Open()
            try {
                if ($name -eq 'libmpv-2.dll') {
                    $stream.Write($Header, 0, $Header.Length)
                } elseif ($Case -ne 'empty' -or $name -ne 'NOTICES.txt') {
                    $stream.WriteByte(1)
                }
            } finally {
                $stream.Dispose()
            }
        }
    } finally {
        $zip.Dispose()
    }
    return (Get-FileHash -Algorithm SHA256 -LiteralPath $Path).Hash
}

$root = Join-Path ([IO.Path]::GetTempPath()) "Guidecast package $([Guid]::NewGuid().ToString('N'))"
$null = [IO.Directory]::CreateDirectory($root)
try {
    # Only the machine header fields read by Assert-GuidecastX64. Never loaded.
    $amd64 = [byte[]]::new(128)
    $amd64[0] = 0x4d
    $amd64[1] = 0x5a
    $amd64[60] = 64
    $amd64[64] = 0x50
    $amd64[65] = 0x45
    $amd64[68] = 0x64
    $amd64[69] = 0x86
    $x86 = $amd64.Clone()
    $x86[68] = 0x4c
    $x86[69] = 1
    $digest = New-FixtureArchive "$root/test.zip" $amd64 'valid'
    Assert-Refused 'Media archive SHA-256 mismatch.' {
        Expand-GuidecastMedia "$root/test.zip" ('0' * 64) "$root/mismatch"
    }
    if (Test-Path -LiteralPath "$root/mismatch") { throw 'Extraction before digest verification.' }
    foreach ($case in 'extra', 'traversal', 'empty', 'x86') {
        $header = $amd64
        if ($case -eq 'x86') { $header = $x86 }
        $inputHash = New-FixtureArchive "$root/$case.zip" $header $case
        $expected = switch ($case) {
            extra { 'Unexpected media archive contents.' }
            x86 { 'Expected an AMD64 PE binary.' }
            default { 'Missing, empty or oversized media input.' }
        }
        Assert-Refused $expected {
            Expand-GuidecastMedia "$root/$case.zip" $inputHash "$root/$case"
        }
    }
    if (Test-Path -LiteralPath "$root/outside.h") { throw 'Unexpected path outside archive destination.' }
    Expand-GuidecastMedia "$root/test.zip" $digest "$root/media"

    $stage = "$root/stage"
    $hostDir = "$root/runner"
    $null = [IO.Directory]::CreateDirectory("$hostDir/data/flutter_assets")
    foreach ($name in $RuntimeFiles) { [IO.File]::WriteAllBytes("$hostDir/$name", $amd64) }
    foreach ($name in 'stale.dll', 'data/account.id', 'data/icudtl.dat', 'data/app.so', 'data/flutter_assets/AssetManifest.bin') {
        [IO.File]::WriteAllText("$hostDir/$name", 'synthetic')
    }
    Copy-GuidecastStage $hostDir "$root/media" $stage
    Assert-Refused 'Installer staging directory must be new.' { Copy-GuidecastStage $hostDir "$root/media" $stage }
    foreach ($name in 'stale.dll', 'data/account.id', 'include') {
        if (Test-Path -LiteralPath "$stage/$name") { throw 'Unexpected staged file.' }
    }
    foreach ($name in 'libmpv-2.dll', 'MEDIA-NOTICES.txt', 'data/app.so', 'data/flutter_assets/AssetManifest.bin') {
        if (-not (Test-Path -LiteralPath "$stage/$name" -PathType Leaf)) { throw 'Missing staged file.' }
    }

    $table = @('  DLL Name: KERNEL32.dll', ' DLL Name: api-ms-win-crt-runtime-l1-1-0.dll')
    $table += 'DLL Name: api-ms-win-core-path-l1-1-0.dll'
    $engine = $table + @('DLL Name: MSVCP140.dll', 'DLL Name: OLEACC.dll', 'DLL Name: UIAutomationCore.dll')
    Assert-GuidecastImports 'flutter_windows.dll' $stage $engine
    Assert-GuidecastImports 'guidecast_mpv.dll' $stage ($table + 'DLL Name: libmpv-2.dll')
    Assert-Refused 'Media bridge does not import the packaged decoder.' {
        Assert-GuidecastImports 'guidecast_mpv.dll' $stage $table
    }
    Assert-Refused 'No native import table.' { Assert-GuidecastImports 'test.dll' $stage @('other text') }
    Assert-Refused 'Invalid native import name.' {
        Assert-GuidecastImports 'test.dll' $stage ($table + 'DLL Name: ../other.dll')
    }
    # MSVC is installed on the build PC. Its runtime still has to be staged.
    Remove-Item -LiteralPath "$stage/msvcp140.dll"
    foreach ($missing in 'MSVCP140.dll', 'libwinpthread-1.dll', 'api-ms-win-fake-l1-1-0.dll', 'api-ms-win-core-path-l1-2-0.dll', 'ext-ms-unlisted.dll', 'uiautomationcore-fake.dll') {
        Assert-Refused 'Unbundled native dependency.' {
            Assert-GuidecastImports 'test.dll' $stage ($table + "DLL Name: $missing")
        }
    }

    [IO.File]::WriteAllText("$root/fixture.bin", 'abc')
    Copy-GuidecastWithChecksum $root 'fixture.bin' "$root/copy"
    $sidecar = Get-Content -LiteralPath "$root/copy/fixture.bin.sha256" -Raw
    if ($sidecar.TrimEnd() -cne 'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad *fixture.bin') {
        throw 'Wrong SHA-256 file.'
    }
} finally {
    Remove-Item -LiteralPath $root -Recurse -Force
}
Write-Host 'Synthetic media validation, staging, native imports and checksums passed.'
