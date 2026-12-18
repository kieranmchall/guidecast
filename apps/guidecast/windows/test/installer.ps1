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
    if ([IO.File]::ReadAllText($marker) -cne $sentinel) { throw 'Synthetic local data changed.' }
    if ((Get-FileHash -LiteralPath $accountFile).Hash -cne $accountHash) {
        throw 'The installation handle changed.'
    }
}

function Assert-GuidecastLock([bool]$Held) {
    # Probe the existing file without creating it. Only ERROR_SHARING_VIOLATION
    # proves exclusion. Absence and other I/O failures must fail the check.
    try {
        $probe = [IO.File]::Open($lockFile, [IO.FileMode]::Open, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
    } catch {
        if ($Held -and $_.Exception.GetBaseException().HResult -eq -2147024864) { return }
        throw 'Could not verify the installation lock.'
    }
    $probe.Dispose()
    if ($Held) { throw 'The running host did not hold the installation lock.' }
}

function Test-InstalledGuidecast {
    $exe = Join-Path $install 'guidecast.exe'
    $start = [Diagnostics.ProcessStartInfo]::new($exe)
    $start.WorkingDirectory = $install
    $start.UseShellExecute = $false
    # Drain both streams without logging or saving application output.
    $start.RedirectStandardOutput = $true
    $start.RedirectStandardError = $true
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
        Assert-GuidecastLock $true
        if (![regex]::IsMatch([IO.File]::ReadAllText($accountFile), '\A[0-9a-f]{32}\z')) {
            throw 'Invalid installation handle.'
        }
        if (!$app.CloseMainWindow() -or !$app.WaitForExit(15000) -or $app.ExitCode -ne 0) {
            throw 'The installed host did not close cleanly.'
        }
    } finally {
        # Only clean up the process we started, and only after a failure.
        if (!$app.HasExited) {
            $app.Kill()
            $null = $app.WaitForExit(5000)
        }
        $app.Dispose()
    }
    Assert-GuidecastLock $false
}

$null = New-Item -Path $work -ItemType Directory
try {
    # Use check.ps1's release build and compile one adjacent file version.
    # No decoder, credentials, signing or package uploads.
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
    $accountHash = (Get-FileHash -LiteralPath $accountFile).Hash
    Assert-GuidecastProfile
    Write-Host 'Installed host produced its first frame, created its handle and released its lock.'

    Invoke-GuidecastSetup $newer 0
    Assert-GuidecastInstalled $newer
    Assert-GuidecastProfile
    Test-InstalledGuidecast
    Assert-GuidecastProfile
    Write-Host 'Upgraded host produced its first frame, preserved the handle and released its lock.'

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
    [IO.File]::Delete($lockFile)
    [IO.File]::Delete($accountFile)
    [IO.File]::Delete($marker)
    [IO.Directory]::Delete($profileDir)
    Write-Host 'Uninstall preserved the profile. No sign-in, library migration or playback was exercised.'
} finally {
    Remove-Item -LiteralPath $work -Recurse -Force
}
