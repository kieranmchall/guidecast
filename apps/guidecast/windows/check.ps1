#Requires -Version 7.2
. "$PSScriptRoot/build.ps1"
# Exercise the shared packaging path without compiling or running a decoder.
$null = [scriptblock]::Create((Get-Content -LiteralPath "$PSScriptRoot/package.ps1" -Raw))
& "$PSScriptRoot/test/packaging.ps1"

if ($env:GITHUB_ACTIONS -eq 'true') {
    # Test synthetic Win32 power events and the production credential wrapper
    # on its own newly generated item. Neither test suspends the runner.
    $testBuild = "$AppRoot/build/windows/envelope-test"
    cmake -S "$PSScriptRoot/test" -B $testBuild -G 'Visual Studio 17 2022' -A x64
    if ($LASTEXITCODE -ne 0) { throw 'Windows native test configuration failed.' }
    cmake --build $testBuild --config Release
    if ($LASTEXITCODE -ne 0) { throw 'Windows native test compilation failed.' }
    & "$testBuild/Release/windows_power.exe"
    if ($LASTEXITCODE -ne 0) { throw 'Windows power lifecycle contract failed.' }
    & "$testBuild/Release/windows_envelope.exe"
    if ($LASTEXITCODE -ne 0) { throw 'Synthetic DPAPI isolation or cleanup failed.' }

    Push-Location -LiteralPath $RepoRoot
    try {
        dart apps/guidecast/test/windows_library_scale.dart
        if ($LASTEXITCODE -ne 0) { throw 'Windows library scale check failed.' }
    } finally {
        Pop-Location
    }
}

foreach ($suite in @(
    'network/network_core', 'network/network_testing', 'network/network_dio',
    'database/database_core', 'database/database_testing', 'database/database_sqlite',
    'vault/vault_core', 'vault/vault_testing', 'vault/vault_platform'
)) {
    Push-Location -LiteralPath "$RepoRoot/packages/shared/$suite"
    try {
        dart test --reporter expanded
        if ($LASTEXITCODE -ne 0) { throw 'Shared Windows contract checks failed.' }
    } finally {
        Pop-Location
    }
}

Push-Location -LiteralPath $AppRoot
try {
    flutter test --no-pub --reporter expanded test/windows_setup_test.dart test/windows_viewing_test.dart test/windows_sleep_test.dart test/sign_in_test.dart test/catalogue_test.dart test/protection_test.dart
    if ($LASTEXITCODE -ne 0) { throw 'Windows setup or synthetic viewing checks failed.' }
} finally {
    Pop-Location
}

Build-GuidecastHost

# Check the actual staged host and redistributables even when the reviewed
# decoder archive is unavailable. Use the x64 tools from Visual Studio.
. "$PSScriptRoot/packaging.ps1"
$vswhere = Join-Path ([Environment]::GetFolderPath('ProgramFilesX86')) 'Microsoft Visual Studio/Installer/vswhere.exe'
$tools = @(& $vswhere -latest -products '*' -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -find 'VC\Tools\MSVC\**\bin\Hostx64\x64\dumpbin.exe')
if ($LASTEXITCODE -ne 0 -or $tools.Count -eq 0) { throw 'Missing x64 import inspector.' }
$dumpbin = $tools[0]
$stage = Join-Path "$AppRoot/build/windows" "host-imports-$([Guid]::NewGuid().ToString('N'))"
try {
    Copy-GuidecastHost $Runner $stage
    foreach ($binary in (Get-ChildItem -LiteralPath $stage -File)) {
        $dependencies = & $dumpbin /nologo /dependents $binary.FullName
        if ($LASTEXITCODE -ne 0) { throw 'Cannot inspect host imports.' }
        # Feed the same strict dependency check used for the complete installer.
        $table = @(foreach ($line in $dependencies) {
            if ($line -match '^\s+(\S.*\.(?:dll|drv))\s*$') { "DLL Name: $($Matches[1])" }
        })
        if ($env:GITHUB_ACTIONS -eq 'true') {
            # Only allow simple module names from this synthetic release host.
            foreach ($row in $table) {
                if ($row -match '^DLL Name: ([a-z0-9][a-z0-9_.-]{0,79}\.(dll|drv))$') {
                    $module = $Matches[1]
                    if ($module -notin $WindowsInbox -and !(Test-Path -LiteralPath "$stage/$module" -PathType Leaf)) {
                        Write-Host "Unresolved release host import $module"
                    }
                }
            }
        }
        Assert-GuidecastImports -Path $binary.FullName -Stage $stage -Table $table
    }
} finally {
    if (Test-Path -LiteralPath $stage) { Remove-Item -LiteralPath $stage -Recurse -Force }
}
Write-Host 'Staged release host imports and native asset bindings passed.'
Write-Host 'Windows contracts, host setup, synthetic viewing and unsigned x64 runner passed. Installer and media not exercised.'
