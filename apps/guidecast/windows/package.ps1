#Requires -Version 7.2
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$MediaArchive,
    [Parameter(Mandatory)][ValidatePattern('^[A-Fa-f0-9]{64}$')][string]$MediaSha256,
    [Parameter(Mandatory)][string]$MinGWBin,
    [Parameter(Mandatory)][string]$InnoCompiler
)
. "$PSScriptRoot/build.ps1"

. "$PSScriptRoot/packaging.ps1"

$MinGWBin = (Resolve-Path -LiteralPath $MinGWBin).Path
$InnoCompiler = (Resolve-Path -LiteralPath $InnoCompiler).Path
$Work = "$AppRoot/build/windows/package-$([Guid]::NewGuid().ToString('N'))"
$Stage = "$Work/stage"
$Output = "$AppRoot/build/windows/installer"
$Installer = "Guidecast-$Version-windows-x64-unsigned.exe"
$null = [IO.Directory]::CreateDirectory($Work)
try {
    Expand-GuidecastMedia $MediaArchive $MediaSha256 "$Work/media"
    Build-GuidecastHost
    Copy-GuidecastStage $Runner "$Work/media" $Stage

    # Compile the repository bridge, preserving the private stream, allowlist
    # and redaction policy. Export only its Dart entry points.
    $player = "$RepoRoot/packages/shared/player/player_mpv"
    $bindings = "$player/lib/src/native.dart"
    $bridge = "$player/src/bridge.c"
    $definition = "$Work/exports.def"
    Invoke-GuidecastExports $bindings $bridge $definition
    & "$MinGWBin/gcc.exe" -std=c11 -O2 -shared -static-libgcc -Wno-attributes "-I$Work/media/include" $bridge $definition "$Stage/libmpv-2.dll" '-Wl,-Bstatic' -lwinpthread '-Wl,-Bdynamic' -o "$Stage/guidecast_mpv.dll"
    if ($LASTEXITCODE -ne 0) { throw 'Windows media bridge compilation failed.' }
    Assert-GuidecastX64 "$Stage/guidecast_mpv.dll"
    $bridgeTable = $null
    $decoderTable = $null
    foreach ($binary in (Get-ChildItem -LiteralPath $Stage -File)) {
        if ($binary.Extension -in '.dll', '.exe') {
            $table = & "$MinGWBin/objdump.exe" -p $binary.FullName
            if ($LASTEXITCODE -ne 0) { throw 'Cannot inspect native imports.' }
            Assert-GuidecastImports -Path $binary.FullName -Stage $Stage -Table $table
            if ($binary.Name -ceq 'guidecast_mpv.dll') { $bridgeTable = $table }
            if ($binary.Name -ceq 'libmpv-2.dll') {
                # Discard potentially large decoder unwind tables after the exports.
                $names = $false
                $decoderTable = @(foreach ($row in $table) {
                    if ($row -match '^\s*\[Ordinal/Name Pointer\] Table') { $names = $true }
                    if ($names -and [string]::IsNullOrWhiteSpace($row)) { break }
                    $row
                })
            }
        }
    }

    if (!$bridgeTable) { throw 'Missing Windows media bridge export table.' }
    Invoke-GuidecastExports $bindings $bridge $definition -Table $bridgeTable
    Assert-GuidecastDecoderSymbols $bridgeTable $decoderTable
    New-GuidecastInstaller $InnoCompiler $Stage $Version $FileVersion "$Work/output" $Output
    Write-Host "Built $Installer and its SHA-256 file. No signing or publication performed."
} finally {
    Remove-Item -LiteralPath $Work -Recurse -Force
}
