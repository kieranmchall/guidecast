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
    $manifest = 'data/flutter_assets/NativeAssetsManifest.json'
    $vault = 'package:vault_platform/src/windows_records.dart'
    $sqlite = 'package:sqlite3/src/ffi/libsqlite3.g.dart'
    $playerId = 'package:player_mpv/src/engine.dart'
    $assets = @{
        $vault = @('absolute', 'guidecast_credentials.dll')
        $sqlite = @('absolute', 'sqlite3.dll')
        $playerId = @('system', 'guidecast_mpv.dll')
        'unrelated' = @('absolute', 'other.dll')
    }
    $fixture = @{
        'format-version' = @(1, 0, 0)
        'native-assets' = @{
            windows_x64 = $assets
            linux_x64 = @{ $playerId = @('absolute', 'libguidecast_mpv.so') }
        }
    }
    $original = ConvertTo-Json -InputObject $fixture -Depth 8
    foreach ($bad in 'missing', 'part-id', 'case-id', 'mode', 'case-mode', 'name', 'case-name',
             'relative', 'absolute', 'directory', 'extra', 'short', 'nested', 'string', 'null', 'duplicate') {
        $invalid = $original | ConvertFrom-Json -AsHashtable
        $items = $invalid['native-assets']['windows_x64']
        switch ($bad) {
            'missing' { $items.Remove($playerId) }
            'part-id' {
                $items['package:player_mpv/src/native.dart'] = $items[$playerId]
                $items.Remove($playerId)
            }
            'case-id' {
                $entry = $items[$playerId]
                $items.Remove($playerId)
                $items[$playerId.ToUpperInvariant()] = $entry
            }
            'mode' { $items[$playerId][0] = 'absolute' }
            'case-mode' { $items[$playerId][0] = 'SYSTEM' }
            'name' { $items[$playerId][1] = 'libmpv-2.dll' }
            'case-name' { $items[$playerId][1] = 'Guidecast_mpv.dll' }
            'relative' { $items[$playerId][1] = '../guidecast_mpv.dll' }
            'absolute' { $items[$playerId][1] = 'C:\other\guidecast_mpv.dll' }
            'directory' { $items[$playerId][1] = '.\guidecast_mpv.dll' }
            'extra' { $items[$playerId] += 'extra' }
            'short' { $items[$playerId] = @('system') }
            'nested' { $items[$playerId][1] = @('guidecast_mpv.dll') }
            'string' { $items[$playerId] = 'system guidecast_mpv.dll' }
            'null' { $items[$playerId] = $null }
        }
        $before = ConvertTo-Json -InputObject $invalid -Depth 8 -Compress
        if ($bad -eq 'duplicate') {
            $before = $before.Replace('"windows_x64":{', '"windows_x64":{"package:player_mpv/src/engine.dart":["system","wrong.dll"],')
        }
        [IO.File]::WriteAllText("$root/invalid.json", $before)
        Assert-Refused 'Cannot verify the Windows media bridge binding.' {
            Set-GuidecastAssetBindings "$root/invalid.json"
        }
        if ([IO.File]::ReadAllText("$root/invalid.json") -cne $before) { throw 'Changed invalid media bindings.' }
    }
    foreach ($bad in 'missing', 'other-name', 'wrong-mode', 'extra-element') {
        $invalid = $original | ConvertFrom-Json -AsHashtable
        $items = $invalid['native-assets']['windows_x64']
        switch ($bad) {
            'missing' { $items.Remove($vault) }
            'other-name' { $items[$sqlite][1] = 'other.dll' }
            'wrong-mode' { $items[$vault][0] = 'system' }
            'extra-element' { $items[$sqlite] += 'extra' }
        }
        $before = ConvertTo-Json -InputObject $invalid -Depth 8
        [IO.File]::WriteAllText("$root/invalid.json", $before)
        Assert-Refused 'Cannot bind the installed Windows storage libraries.' {
            Set-GuidecastAssetBindings "$root/invalid.json"
        }
        if ([IO.File]::ReadAllText("$root/invalid.json") -cne $before) { throw 'Changed invalid bindings.' }
    }
    [IO.File]::WriteAllText("$hostDir/$manifest", $original)
    Copy-GuidecastStage $hostDir "$root/media" $stage
    $staged = [IO.File]::ReadAllText("$stage/$manifest") | ConvertFrom-Json -AsHashtable
    $bound = $staged['native-assets']['windows_x64']
    if (($bound[$vault] -join ' ') -cne 'system guidecast_credentials.dll' -or
        ($bound[$sqlite] -join ' ') -cne 'system sqlite3.dll' -or
        ($bound[$playerId] -join ' ') -cne 'system guidecast_mpv.dll' -or
        ($staged['native-assets']['linux_x64'][$playerId] -join ' ') -cne 'absolute libguidecast_mpv.so' -or
        ($staged['format-version'] -join '.') -cne '1.0.0' -or
        ($bound['unrelated'] -join ' ') -cne 'absolute other.dll' -or
        [IO.File]::ReadAllText("$hostDir/$manifest") -cne $original) {
        throw 'Staging did not isolate the Windows native asset bindings.'
    }
    Assert-Refused 'Installer staging directory must be new.' { Copy-GuidecastStage $hostDir "$root/media" $stage }
    foreach ($name in 'stale.dll', 'data/account.id', 'include') {
        if (Test-Path -LiteralPath "$stage/$name") { throw 'Unexpected staged file.' }
    }
    foreach ($name in 'libmpv-2.dll', 'MEDIA-NOTICES.txt', 'data/app.so', 'data/flutter_assets/AssetManifest.bin') {
        if (-not (Test-Path -LiteralPath "$stage/$name" -PathType Leaf)) { throw 'Missing staged file.' }
    }

    # First check the actual checkout, including any new @Native entry points.
    $player = "$RepoRoot/packages/shared/player/player_mpv"
    Invoke-GuidecastExports "$player/lib/src/native.dart" "$player/src/bridge.c" "$root/actual.def"

    # Two inert declarations, deliberately in different orders. No compilation.
    $bindings = @"
part of 'engine.dart';
@Native<Int Function(Pointer<Void>, Int)>(symbol: 'gc_external')
external int _external(Pointer<Void> handle, int index);
@Native<Int Function(Pointer<Void>, Pointer<Uint8>, Int)>(symbol: 'gc_attach')
external int _attach(Pointer<Void> handle, Pointer<Uint8> bytes, int size);
"@
    $bridge = @'
API int gc_attach(Player *p, const uint8_t *data, int length) {
}
API int gc_external(Player *p, int index) {
}
'@
    $definition = "$root/fixture.def"
    [IO.File]::WriteAllText("$root/native.dart", $bindings)
    [IO.File]::WriteAllText("$root/bridge.c", $bridge)
    Invoke-GuidecastExports "$root/native.dart" "$root/bridge.c" $definition
    if ([IO.File]::ReadAllText($definition) -cne "LIBRARY guidecast_mpv`nEXPORTS`n    gc_attach`n    gc_external`n") {
        throw 'Unexpected media bridge export list.'
    }
    foreach ($bad in 'duplicate', 'syntax', 'invalid-name', 'missing', 'signature', 'extra-c') {
        $dart = $bindings
        $c = $bridge
        switch ($bad) {
            'duplicate' { $dart = $bindings.Replace('gc_attach', 'gc_external') }
            'syntax' { $dart = $bindings.Replace('symbol:', 'other:') }
            'invalid-name' { $dart = $bindings.Replace('gc_attach', 'gc_attach=other') }
            'missing' { $c = $bridge.Replace('gc_attach', 'gc_unexpected') }
            'signature' { $c = $bridge.Replace('int index', 'int64_t index') }
            'extra-c' { $c += "`nAPI int gc_unknown(Player *p) {`n}" }
        }
        [IO.File]::WriteAllText("$root/bad.dart", $dart)
        [IO.File]::WriteAllText("$root/bad.c", $c)
        Assert-Refused 'Invalid Windows media bridge declarations.' {
            Invoke-GuidecastExports "$root/bad.dart" "$root/bad.c" "$root/$bad.def"
        }
        if (Test-Path -LiteralPath "$root/$bad.def") { throw 'Invalid linker input was written.' }
    }

    # GNU objdump -p export table format from a two-function inert PE stub.
    $exports = @(
        'Number in:', '  Export Address Table 00000002', '  [Name Pointer/Ordinal] Table 00000002',
        '', 'Export Address Table -- Ordinal Base 1', '  Ordinal Address Type',
        '  [   0] +base[   1] 00001000 Export RVA', '  [   1] +base[   2] 00001001 Export RVA',
        '', '[Ordinal/Name Pointer] Table -- Ordinal Base 1', '  Ordinal Hint Name',
        "`t[   0] +base[   1]  0000 gc_attach", "`t[   1] +base[   2]  0001 gc_external"
    )
    Invoke-GuidecastExports "$root/native.dart" "$root/bridge.c" $definition -Table $exports
    foreach ($bad in 'missing', 'extra', 'wrong-case', 'prefix', 'tab', 'suffix',
             'unnamed', 'forwarder', 'malformed', 'alias') {
        $invalid = $exports.Clone()
        switch ($bad) {
            'missing' { $invalid[-1] = '' }
            'extra' { $invalid += '  [   2] +base[   3] 0002 gc_other' }
            'wrong-case' { $invalid[-1] = $invalid[-1].Replace('gc_external', 'gc_External') }
            'prefix' { $invalid[-1] = $invalid[-1].Replace('gc_external', ' gc_external') }
            'tab' { $invalid[-1] = $invalid[-1].Replace('gc_external', "`tgc_external") }
            'suffix' { $invalid[-1] += ' ' }
            'unnamed' { $invalid[1] = '  Export Address Table 00000003' }
            'forwarder' { $invalid[6] = '  [   0] +base[   1] 00001000 Forwarder RVA' }
            'malformed' { $invalid[-1] = 'gc_external' }
            'alias' { $invalid[7] = $invalid[7].Replace('00001001', '00001000') }
        }
        Assert-Refused 'Windows media bridge exports do not match.' {
            Invoke-GuidecastExports "$root/native.dart" "$root/bridge.c" $definition -Table $invalid
        }
    }

    # GNU objdump -p output from an inert x64 DLL pair. Only the decoder
    # module's own entries can satisfy the bridge's case-sensitive imports.
    $imports = @(
        "`tDLL Name: libmpv-2.dll", "`tvma:     Ordinal  Hint  Member-Name  Bound-To",
        "`t00006040  <none>  0000  mpv_command_async", "`t00006048  <none>  0001  mpv_create",
        '', "`tDLL Name: KERNEL32.dll", "`tvma:     Ordinal  Hint  Member-Name  Bound-To",
        "`t00006050  <none>  0010  Sleep"
    )
    $decoder = @(
        'Export Address Table -- Ordinal Base 1', 'Ordinal Address Type',
        '[0] +base[1] 00001000 Export RVA', '[1] +base[2] 00001010 Export RVA',
        '[2] +base[3] 00001020 Export RVA', '',
        '[Ordinal/Name Pointer] Table -- Ordinal Base 1', "`t          Ordinal   Hint Name",
        "`t[   0] +base[   1]  0000 mpv_command_async", "`t[   1] +base[   2]  0001 mpv_create",
        "`t[   2] +base[   3]  0002 mpv_set_option_string"
    )
    Assert-GuidecastDecoderSymbols $imports $decoder
    # Before binutils 2.43, named imports had no separate Ordinal column.
    $oldImports = @(
        "`tDLL Name: libmpv-2.dll", "`tvma:  Hint/Ord Member-Name Bound-To",
        "`t6040`t    1  mpv_command_async", "`t6048`t    2  mpv_create"
    )
    $oldExports = @(
        $decoder[0], $decoder[2], $decoder[3], $decoder[4], '',
        '[Ordinal/Name Pointer] Table', "`t[   0] mpv_command_async", "`t[   1] mpv_create", "`t[   2] mpv_set_option_string"
    )
    Assert-GuidecastDecoderSymbols $oldImports $oldExports
    # Keep the real column delimiters. Only the PE name itself changes.
    foreach ($prefix in ' ', "`t") {
        $badModule = $imports.Clone()
        $badModule[0] = "`tDLL Name: ${prefix}libmpv-2.dll"
        Assert-Refused 'Windows decoder exports do not match the media bridge imports.' {
            Assert-GuidecastDecoderSymbols $badModule $decoder
        }
        foreach ($legacy in $false, $true) {
            $calls = $imports.Clone()
            $symbols = $decoder.Clone()
            $index = 9
            if ($legacy) {
                $calls = $oldImports.Clone()
                $symbols = $oldExports.Clone()
                $index = 7
            }
            $badCalls = $calls.Clone()
            $badCalls[3] = $calls[3].Replace('mpv_create', "${prefix}mpv_create")
            Assert-Refused 'Windows decoder exports do not match the media bridge imports.' {
                Assert-GuidecastDecoderSymbols $badCalls $symbols
            }
            $symbols[$index] = $symbols[$index].Replace('mpv_create', "${prefix}mpv_create")
            Assert-Refused 'Windows decoder exports do not match the media bridge imports.' {
                Assert-GuidecastDecoderSymbols $calls $symbols
            }
        }
    }
    # The final space or tab belongs to the symbol, even on a padded row.
    $oldSpaced = $oldExports.Clone()
    $oldSpaced[7] = '  [   1] mpv_create '
    Assert-Refused 'Windows decoder exports do not match the media bridge imports.' {
        Assert-GuidecastDecoderSymbols $oldImports $oldSpaced
    }
    $oldSpaced = $oldImports.Clone()
    $oldSpaced[3] += "`t"
    Assert-Refused 'Windows decoder exports do not match the media bridge imports.' {
        Assert-GuidecastDecoderSymbols $oldSpaced $oldExports
    }
    $oldExports[6] = '[0] mpv_unknown'
    Assert-Refused 'Windows decoder exports do not match the media bridge imports.' {
        Assert-GuidecastDecoderSymbols $oldImports $oldExports
    }
    Assert-Refused 'Missing Windows decoder export table.' {
        Assert-GuidecastDecoderSymbols $imports $null
    }
    foreach ($bad in 'wrong-dll', 'ordinal', 'no-create', 'absent', 'case', 'import-suffix',
             'export-suffix', 'forwarder', 'zero', 'ambiguous') {
        $calls = $imports.Clone()
        $symbols = $decoder.Clone()
        switch ($bad) {
            'wrong-dll' { $calls[0] = 'DLL Name: other.dll' }
            'ordinal' { $calls[2] = '00006040 1 <none> <none>' }
            'no-create' { $calls[3] = "`t00006048  <none>  0002  mpv_set_option_string" }
            'absent' { $symbols[8] = '[0] +base[1] 0000 mpv_unknown' }
            'case' { $symbols[9] = '[1] +base[2] 0001 MPV_Create' }
            'import-suffix' { $calls[3] += "`t" }
            'export-suffix' { $symbols[9] = '  [   1] +base[   2]  0001 mpv_create ' }
            'forwarder' { $symbols[2] = '[0] +base[1] 00001000 Forwarder RVA -- other.mpv_command_async' }
            'zero' { $symbols[3] = '[1] +base[2] 00000000 Export RVA' }
            'ambiguous' { $symbols[10] = '[2] +base[3] 0002 mpv_create' }
        }
        Assert-Refused 'Windows decoder exports do not match the media bridge imports.' {
            Assert-GuidecastDecoderSymbols $calls $symbols
        }
    }

    $table = @('  DLL Name: KERNEL32.dll', ' DLL Name: api-ms-win-crt-runtime-l1-1-0.dll')
    $table += 'DLL Name: api-ms-win-core-path-l1-1-0.dll'
    $engine = $table + @('DLL Name: MSVCP140.dll', 'DLL Name: OLEACC.dll', 'DLL Name: UIAutomationCore.dll')
    Assert-GuidecastImports 'flutter_windows.dll' $stage $engine
    Assert-GuidecastImports 'guidecast_mpv.dll' $stage ($table + 'DLL Name: libmpv-2.dll')
    Assert-Refused 'Media bridge does not import the packaged decoder.' {
        Assert-GuidecastImports 'guidecast_mpv.dll' $stage $table
    }
    Remove-Item -LiteralPath "$stage/libmpv-2.dll"
    Assert-Refused 'Unbundled native dependency.' {
        Assert-GuidecastImports 'guidecast_mpv.dll' $stage ($table + 'DLL Name: libmpv-2.dll')
    }
    Assert-Refused 'No native import table.' { Assert-GuidecastImports 'test.dll' $stage @('other text') }
    Assert-Refused 'Invalid native import name.' {
        Assert-GuidecastImports 'test.dll' $stage ($table + 'DLL Name: ../other.dll')
    }
    Assert-Refused 'Invalid native import name.' {
        Assert-GuidecastImports 'test.dll' $stage ($table + 'DLL Name: KERNEL32.dll ')
    }
    foreach ($name in "`tDLL Name:  libmpv-2.dll", "`tDLL Name: `tlibmpv-2.dll") {
        Assert-Refused 'Invalid native import name.' {
            Assert-GuidecastImports 'guidecast_mpv.dll' $stage ($table + $name)
        }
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
Write-Host 'Synthetic media validation, staging, bridge exports, native imports and checksums passed.'
