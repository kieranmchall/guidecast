#Requires -Version 7.2
. "$PSScriptRoot/build.ps1"
# Exercise the shared packaging path without compiling or running a decoder.
$null = [scriptblock]::Create((Get-Content -LiteralPath "$PSScriptRoot/package.ps1" -Raw))
& "$PSScriptRoot/test/packaging.ps1"

if ($env:GITHUB_ACTIONS -eq 'true') {
    # Exercise the production C wrapper on its own newly generated item.
    $testBuild = "$AppRoot/build/windows/envelope-test"
    cmake -S "$PSScriptRoot/test" -B $testBuild -G 'Visual Studio 17 2022' -A x64
    if ($LASTEXITCODE -ne 0) { throw 'Credential test configuration failed.' }
    cmake --build $testBuild --config Release
    if ($LASTEXITCODE -ne 0) { throw 'Credential test compilation failed.' }
    & "$testBuild/Release/windows_envelope.exe"
    if ($LASTEXITCODE -ne 0) { throw 'Synthetic DPAPI isolation or cleanup failed.' }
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
    flutter test --no-pub --reporter expanded test/windows_setup_test.dart test/sign_in_test.dart test/catalogue_test.dart test/protection_test.dart
    if ($LASTEXITCODE -ne 0) { throw 'Windows setup checks failed.' }
} finally {
    Pop-Location
}

Build-GuidecastHost
Write-Host 'Windows contracts, host setup and unsigned x64 runner passed. Installer and media not exercised.'
