#Requires -Version 7.2
. "$PSScriptRoot/build.ps1"
# Check the packaging script parses without invoking a compiler or packaging media.
$null = [scriptblock]::Create((Get-Content -LiteralPath "$PSScriptRoot/package.ps1" -Raw))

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
