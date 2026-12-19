#Requires -Version 7.2
[CmdletBinding()]
param([Parameter(Mandatory)][string]$InnoCompiler)

# The real installer creates a current-user shortcut and uninstall entry.
# Refuse local, self-hosted, non-PR and non-owner contexts before doing any work.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
if (-not $IsWindows -or $env:GITHUB_ACTIONS -ne 'true' -or
    $env:GUIDECAST_INSTALLER_RUNNER -ne 'github-hosted' -or
    $env:GITHUB_JOB -ne 'windows-setup' -or $env:GITHUB_EVENT_NAME -ne 'pull_request' -or
    $env:GITHUB_REPOSITORY -ne 'kieranmchall/guidecast' -or
    $env:GITHUB_ACTOR -ne 'kieranmchall' -or $env:GITHUB_TRIGGERING_ACTOR -ne 'kieranmchall' -or
    $env:RUNNER_OS -ne 'Windows' -or $env:RUNNER_ARCH -ne 'X64') {
    throw 'Installer validation requires the disposable Guidecast Windows job.'
}
. "$PSScriptRoot/../build.ps1"
. "$PSScriptRoot/../packaging.ps1"

$compiler = (Resolve-Path -LiteralPath $InnoCompiler).Path
$tempRoot = (Resolve-Path -LiteralPath $env:RUNNER_TEMP).Path
if ($RepoRoot -ne (Resolve-Path -LiteralPath $env:GITHUB_WORKSPACE).Path -or
    [IO.Path]::GetRelativePath($tempRoot, $compiler) -notmatch '^guidecast-compiler-[a-f0-9-]+\\tools\\ISCC\.exe$') {
    throw 'Unexpected workspace or compiler location.'
}

# Keep the normal user-level installation contract, even on a CI machine
# where the runner account may also be an administrator.
$definition = Get-Content -LiteralPath "$AppRoot/windows/installer.iss"
if ($definition -notcontains 'PrivilegesRequired=lowest' -or $definition -match '^PrivilegesRequiredOverridesAllowed=') {
    throw 'Only non-elevating installers are allowed.'
}

$local = [Environment]::GetFolderPath('LocalApplicationData')
if ($local -ne $env:LOCALAPPDATA) { throw 'Unexpected local profile location.' }
$programs = [Environment]::GetFolderPath('Programs', 'DoNotVerify')
$profileDir = Join-Path $local 'Guidecast'
$shortcut = Join-Path $programs 'Guidecast.lnk'
$uninstall = 'Microsoft\Windows\CurrentVersion\Uninstall\Guidecast.Windows.x64_is1'
$registration = "HKCU:\Software\$uninstall"
foreach ($path in $profileDir, $shortcut, "$local\Programs\Guidecast", $registration,
         "HKLM:\Software\$uninstall", "HKLM:\Software\WOW6432Node\$uninstall") {
    if (Test-Path -LiteralPath $path) { throw 'Refusing a pre-existing Guidecast installation or profile.' }
}

$work = Join-Path $tempRoot "guidecast-setup-$([Guid]::NewGuid().ToString('N'))"
$install = Join-Path $work 'Test Install'
$marker = Join-Path $profileDir 'installer-test.txt'
$accountFile = Join-Path $profileDir 'account.id'
$lockFile = Join-Path $profileDir 'instance.lock'
$sentinel = [Guid]::NewGuid().ToString('N')
$database = Join-Path $profileDir "$sentinel.sqlite"
$claim = Join-Path $profileDir 'installer-vault.txt'

function Invoke-GuidecastSetup($Package, [int]$Expected, [string]$Destination = $install,
                               [string]$Refusal = 'Guidecast downgrade refused.') {
    $setup = $Package.Installer
    $hash = (Get-FileHash -Algorithm SHA256 -LiteralPath $setup).Hash.ToLowerInvariant()
    $sidecar = (Get-Content -LiteralPath "$setup.sha256" -Raw).TrimEnd()
    if ($sidecar -cne "$hash *$([IO.Path]::GetFileName($setup))") {
        throw 'Unverified installer checksum.'
    }
    Assert-GuidecastUnsigned $setup
    $log = Join-Path $work "$([Guid]::NewGuid().ToString('N')).log"
    $arguments = '/VERYSILENT /SUPPRESSMSGBOXES /NORESTART /NOCLOSEAPPLICATIONS /DIR="{0}" /LOG="{1}"' -f $Destination, $log
    $process = Start-Process -FilePath $setup -ArgumentList $arguments -Wait -PassThru
    if ($process.ExitCode -ne $Expected) { throw "Unexpected setup result $($process.ExitCode)." }
    if ($Expected -eq 7 -and !(Select-String -LiteralPath $log -SimpleMatch $Refusal -Quiet)) {
        throw 'The older version failed for an unexpected reason.'
    }
}

function Assert-GuidecastInstalled($Package) {
    $entry = Get-ItemProperty -LiteralPath $registration
    if ($entry.DisplayVersion -ne $Package.Version -or
        [IO.Path]::TrimEndingDirectorySeparator($entry.InstallLocation) -ne $install -or
        !(Test-Path -LiteralPath $shortcut -PathType Leaf)) {
        throw 'Per-user installation or shortcut mismatch.'
    }
    $exe = Join-Path $install 'guidecast.exe'
    $shell = New-Object -ComObject WScript.Shell
    if ($shell.CreateShortcut($shortcut).TargetPath -ne $exe) { throw 'Unexpected Start shortcut target.' }
    Assert-GuidecastX64 $exe
    Assert-GuidecastUnsigned $exe
    if ((Get-Item -LiteralPath $exe).VersionInfo.FileVersionRaw -ne $Package.FileVersion) {
        throw 'Installed runner version mismatch.'
    }
    foreach ($file in (Get-ChildItem -LiteralPath $Package.Stage -File -Recurse)) {
        $target = Join-Path $install ([IO.Path]::GetRelativePath($Package.Stage, $file.FullName))
        if ((Get-FileHash -LiteralPath $target).Hash -ne (Get-FileHash -LiteralPath $file.FullName).Hash) {
            throw 'Installed file differs from the staged host.'
        }
    }
}

function Get-InstalledHashes {
    # Include the uninstaller and its data, which aren't in the host stage.
    foreach ($file in (Get-ChildItem -LiteralPath $install -File -Recurse -Force)) {
        "$($file.FullName) $((Get-FileHash -LiteralPath $file.FullName).Hash)"
    }
}

function Assert-GuidecastProfile {
    if ([IO.File]::GetAttributes($profileDir) -band [IO.FileAttributes]::ReparsePoint) {
        throw 'Unexpected profile location.'
    }
    foreach ($item in (Get-ChildItem -LiteralPath $profileDir -Force)) {
        if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'Unexpected profile link.' }
    }
    if ([IO.File]::ReadAllText($marker) -cne $sentinel) { throw 'Synthetic local data changed.' }
    if ([IO.File]::ReadAllText($accountFile) -cne $accountId) { throw 'The installation handle changed.' }
}

function Test-GuidecastInUse([string]$FilePath) {
    # Probe the existing file without creating it. Only ERROR_SHARING_VIOLATION
    # proves exclusion. Absence and other I/O failures must fail the check.
    try {
        $probe = [IO.File]::Open($FilePath, [IO.FileMode]::Open, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
    } catch {
        if ($_.Exception.GetBaseException().HResult -eq -2147024864) { return $true }
        throw 'Could not verify exclusive access.'
    }
    $probe.Dispose()
    return $false
}

# A release failure must fail an otherwise successful check, but must not
# replace the original diagnostic on a disposable runner.
function Invoke-GuidecastTeardown([bool]$Completed, [string]$Failure, [scriptblock]$Release) {
    try {
        & $Release
    } catch {
        if ($Completed) { throw $Failure }
    }
}

function Invoke-GuidecastFixture([string]$Step) {
    Assert-GuidecastProfile
    if (Test-GuidecastInUse $lockFile) { throw 'Profile is still in use.' }
    $checked = $false
    Push-Location -LiteralPath $AppRoot
    try {
        $env:GUIDECAST_INSTALLER_STEP = $Step
        $env:GUIDECAST_INSTALLER_ACCOUNT = $accountId
        $env:GUIDECAST_INSTALLER_MARKER = $sentinel
        $env:GUIDECAST_INSTALLER_PORT = $listener.LocalEndpoint.Port
        # Keep synthetic values, paths and even failure diagnostics out of logs.
        flutter test --no-pub --plain-name disposable-installer-profile test/windows_installer_profile_test.dart *> $null
        if ($LASTEXITCODE -ne 0) { throw "Installer profile check failed during $Step." }
        if ((Test-Path -LiteralPath $claim -PathType Leaf) -ne ($Step -ne 'cleanup')) {
            throw 'Unexpected installer profile ownership state.'
        }
        $checked = $true
    } finally {
        Invoke-GuidecastTeardown $checked 'Could not release the fixture context.' {
            $env:GUIDECAST_INSTALLER_STEP = $null
            $env:GUIDECAST_INSTALLER_ACCOUNT = $null
            $env:GUIDECAST_INSTALLER_MARKER = $null
            $env:GUIDECAST_INSTALLER_PORT = $null
            Pop-Location
        }
    }
}

# Classify only the two app-local native assets on the exact process we
# started. Preloading alone cannot prove a vault read or database access.
# Do not emit paths, raw module names or manifest contents.
function Get-GuidecastLibraryStatus([Diagnostics.Process]$App) {
    $mapping = 'manifest-unavailable'
    try {
        $path = Join-Path $install 'data/flutter_assets/NativeAssetsManifest.json'
        $manifest = [IO.File]::ReadAllText($path) | ConvertFrom-Json -AsHashtable -ErrorAction Stop
        $assets = $manifest['native-assets']['windows_x64']
        $vault = $assets['package:vault_platform/src/windows_records.dart']
        $sqlite = $assets['package:sqlite3/src/ffi/libsqlite3.g.dart']
        $mapping = if (($vault -join ' ') -cne 'system guidecast_credentials.dll') {
            'vault-mapping-unexpected'
        } elseif (($sqlite -join ' ') -cne 'system sqlite3.dll') {
            'sqlite-mapping-unexpected'
        } else { 'manifest-verified' }
    } catch { $mapping = 'manifest-unavailable' }

    try {
        $App.Refresh()
        if ($App.HasExited) { return 'host-exited' }
        if ($App.MainModule.FileName -ne (Join-Path $install 'guidecast.exe')) { return 'host-changed' }
        $vault = 'vault-absent'
        $sqlite = 'sqlite-absent'
        foreach ($module in $App.Modules) {
            if ($module.ModuleName -eq 'guidecast_credentials.dll') {
                $vault = if ($module.FileName -eq (Join-Path $install 'guidecast_credentials.dll')) {
                    'vault-loaded'
                } else { 'vault-path-unexpected' }
            }
            if ($module.ModuleName -eq 'sqlite3.dll') {
                $sqlite = if ($module.FileName -eq (Join-Path $install 'sqlite3.dll')) {
                    'sqlite-loaded'
                } else { 'sqlite-path-unexpected' }
            }
        }
        return "$mapping $vault $sqlite"
    } catch { return "$mapping modules-unavailable" }
}

function Test-InstalledGuidecast([switch]$SignedIn) {
    if ($SignedIn -and (Test-GuidecastInUse $database)) { throw 'Library already in use.' }
    $exe = Join-Path $install 'guidecast.exe'
    $start = [Diagnostics.ProcessStartInfo]::new($exe)
    $start.WorkingDirectory = $install
    $start.UseShellExecute = $false
    # Drain both streams without logging or saving application output.
    $start.RedirectStandardOutput = $true
    $start.RedirectStandardError = $true
    $closed = $false
    $app = [Diagnostics.Process]::Start($start)
    try {
        $app.BeginOutputReadLine()
        $app.BeginErrorReadLine()
        # FlutterWindow shows its top-level window only on the first frame.
        # MainWindowHandle selects a visible window of this process.
        $timer = [Diagnostics.Stopwatch]::StartNew()
        while ($true) {
            $app.Refresh()
            if ($app.HasExited) { throw 'The installed host exited during startup.' }
            if ($app.MainWindowHandle -ne [IntPtr]::Zero -and $app.MainWindowTitle -ceq 'Guidecast') { break }
            if ($timer.Elapsed.TotalSeconds -gt 45) { throw 'No first frame from the installed host.' }
            Start-Sleep -Milliseconds 100
        }
        if ($app.MainModule.FileName -ne $exe) { throw 'Unexpected host executable.' }
        if (!(Test-GuidecastInUse $lockFile)) { throw 'Host did not lock the profile.' }
        if ($SignedIn) {
            # The first frame can precede asynchronous vault restoration.
            # Only this random library is named in the synthetic login.
            # Avoid competing with the very first SQLite open. We checked
            # exclusive access before launch, when no host could be using it.
            Start-Sleep -Seconds 2
            while ($true) {
                if ($app.HasExited) { throw 'Installed host exited before opening its saved library.' }
                if ($timer.Elapsed.TotalSeconds -gt 60) {
                    $status = Get-GuidecastLibraryStatus $app
                    throw "Installed host did not open its saved library ($status)."
                }
                if (Test-GuidecastInUse $database) { break }
                Start-Sleep -Milliseconds 250
            }
            Start-Sleep -Milliseconds 250
            if (!(Test-GuidecastInUse $database)) { throw 'Installed host lost its library.' }
        }
        if (![regex]::IsMatch([IO.File]::ReadAllText($accountFile), '\A[0-9a-f]{32}\z')) {
            throw 'Invalid installation handle.'
        }
        if (!$app.CloseMainWindow() -or !$app.WaitForExit(15000) -or $app.ExitCode -ne 0) {
            throw 'The installed host did not close cleanly.'
        }
        $closed = $true
    } finally {
        Invoke-GuidecastTeardown $closed 'Could not release the installed host.' {
            try {
                # The host can exit between checking its state and stopping it.
                if (!$closed -and !$app.HasExited) {
                    $app.Kill()
                    $null = $app.WaitForExit(5000)
                }
            } finally {
                $app.Dispose()
            }
        }
    }
    if (Test-GuidecastInUse $lockFile) { throw 'Profile still locked after exit.' }
    if ($SignedIn -and ((Test-GuidecastInUse $database) -or $listener.Pending())) {
        throw 'Host did not release the library or attempted a connection.'
    }
}

$passed = $false
$null = New-Item -Path $work -ItemType Directory
try {
    # Use check.ps1's release build and compile one adjacent file version.
    # No decoder, external accounts, signing or package uploads.
    $initial = [int]$NumberPart
    $other = if ($initial -eq 65535) { $initial - 1 } else { $initial + 1 }
    $packages = @()
    foreach ($number in $initial, $other) {
        $NumberPart = "$number"
        $Version = "$NamePart+$NumberPart"
        $FileVersion = "$NamePart.$NumberPart"
        if ($number -ne $initial) { Build-GuidecastHost }
        $stage = Join-Path $work "stage-$number"
        Copy-GuidecastHost $Runner $stage
        $out = Join-Path $work "output-$number"
        New-GuidecastInstaller $compiler $stage $Version $FileVersion "$work\build-$number" $out
        $packages += [pscustomobject]@{
            Version = $Version
            FileVersion = [version]$FileVersion
            Stage = $stage
            Installer = Join-Path $out "Guidecast-$Version-windows-x64-unsigned.exe"
        }
    }
    $older, $newer = $packages | Sort-Object FileVersion
    Invoke-GuidecastSetup $older 0
    Assert-GuidecastInstalled $older
    Write-Host 'Clean per-user host install, checksum and file hashes passed.'

    # Create the synthetic profile exclusively. Never remove an existing tree.
    $null = New-Item -Path $profileDir -ItemType Directory
    [IO.File]::WriteAllText($marker, $sentinel)
    Test-InstalledGuidecast
    $accountId = [IO.File]::ReadAllText($accountFile)
    Assert-GuidecastProfile
    Write-Host 'Installed host produced its first frame, created its handle and released its lock.'

    # Reserve a local-only destination for the entire lifetime of the
    # synthetic login. Never serve or accept a request, even on loopback.
    $listener = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, 0)
    $listener.ExclusiveAddressUse = $true
    $offline = $false
    try {
        $listener.Start()
        Invoke-GuidecastFixture seed
        Test-InstalledGuidecast -SignedIn
        Assert-GuidecastProfile

        Invoke-GuidecastSetup $newer 0
        Assert-GuidecastInstalled $newer
        Assert-GuidecastProfile
        Test-InstalledGuidecast -SignedIn
        Assert-GuidecastProfile
        Write-Host 'Both installed hosts restored the synthetic library offline and released their locks.'

        # Reopen the upgraded profile with an offline correction. The fixture
        # checks the saved projection only after the real process releases it.
        Invoke-GuidecastFixture correct
        Test-InstalledGuidecast -SignedIn
        Invoke-GuidecastFixture reopen
        if ($listener.Pending()) { throw 'Unexpected synthetic connection.' }
        Write-Host 'Offline guide remapping, refresh rollback, relocking and storage checks passed.'

        $before = @(Get-InstalledHashes)
        Invoke-GuidecastSetup $older 7
        if (Compare-Object -ReferenceObject $before -DifferenceObject @(Get-InstalledHashes)) {
            throw 'Downgrade modified the installed file set.'
        }
        Assert-GuidecastInstalled $newer
        Assert-GuidecastProfile
        $alternate = Join-Path $work 'Other Install'
        Invoke-GuidecastSetup $older 7 $alternate 'Guidecast installation location change refused.'
        if ((Test-Path -LiteralPath $alternate) -or
            (Compare-Object -ReferenceObject $before -DifferenceObject @(Get-InstalledHashes))) {
            throw 'An alternate installation path bypassed downgrade protection.'
        }
        Assert-GuidecastInstalled $newer
        Assert-GuidecastProfile
        Write-Host 'In-place and alternate-directory downgrades refused with the newer files and profile intact.'

        $uninstaller = Join-Path $install 'unins000.exe'
        $removal = Start-Process -FilePath $uninstaller -ArgumentList '/VERYSILENT /SUPPRESSMSGBOXES /NORESTART' -Wait -PassThru
        if ($removal.ExitCode -ne 0 -or (Test-Path -LiteralPath $registration) -or
            (Test-Path -LiteralPath $shortcut) -or (Test-Path -LiteralPath "$install\guidecast.exe")) {
            throw 'Uninstall did not remove the host and registration.'
        }
        Assert-GuidecastProfile
        # Only a verified reset leaves an empty vault. On failure leave
        # the profile to runner teardown and preserve the failing stage.
        Invoke-GuidecastFixture verify
        Invoke-GuidecastFixture cleanup
        if ($listener.Pending()) { throw 'Unexpected synthetic connection.' }
        $offline = $true
    } finally {
        Invoke-GuidecastTeardown $offline 'Could not stop the offline check.' { $listener.Stop() }
    }
    Assert-GuidecastProfile
    [IO.File]::Delete($lockFile)
    [IO.File]::Delete($accountFile)
    [IO.File]::Delete($marker)
    [IO.Directory]::Delete($profileDir)
    $passed = $true
} finally {
    Invoke-GuidecastTeardown $passed 'Could not remove the installer test directory.' {
        Remove-Item -LiteralPath $work -Recurse -Force
    }
}
Write-Host 'Uninstall preserved the library and settings. Offline PIN and storage reset checks passed.'
