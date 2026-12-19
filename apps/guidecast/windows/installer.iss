; Inno Setup 6.3+ for a single Windows profile. Data is outside {app}.
[Setup]
AppId=Guidecast.Windows.x64
AppName=Guidecast
AppVersion={#Version}
AppPublisher=Guidecast
VersionInfoVersion={#FileVersion}
DefaultDirName={localappdata}\Programs\Guidecast
UsePreviousAppDir=no
DisableDirPage=yes
DisableProgramGroupPage=yes
PrivilegesRequired=lowest
ArchitecturesAllowed=x64os
ArchitecturesInstallIn64BitMode=x64os
MinVersion=10.0
CloseApplications=yes
RestartApplications=no
UninstallDisplayIcon={app}\guidecast.exe
OutputBaseFilename=Guidecast-{#Version}-windows-x64-unsigned
SignedUninstaller=no
Compression=lzma2
SolidCompression=yes

[Files]
Source: "{#Stage}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{userprograms}\Guidecast"; Filename: "{app}\guidecast.exe"; WorkingDir: "{app}"

[Code]
const
  Registration = 'Software\Microsoft\Windows\CurrentVersion\Uninstall\Guidecast.Windows.x64_is1';

function PrepareToInstall(var NeedsRestart: Boolean): String;
var
  Previous, Candidate: Int64;
  RegisteredDir, TargetDir, Executable: String;
begin
  Result := '';
  TargetDir := ExpandConstant('{app}');
  Executable := AddBackslash(TargetDir) + 'guidecast.exe';
  { A different /DIR still shares the same profile, shortcut and registration. }
  if RegKeyExists(HKCU, Registration) then
  begin
    if not RegQueryStringValue(HKCU, Registration, 'InstallLocation', RegisteredDir) or
       (RegisteredDir = '') then
      Result := 'Cannot verify the existing Guidecast location. Keep your current installation.'
    else if CompareText(AddBackslash(RegisteredDir), AddBackslash(TargetDir)) <> 0 then
    begin
      Log('Guidecast installation location change refused.');
      Result := 'Guidecast is already installed. Use the existing installation folder to protect your library.';
    end
    else if not FileExists(Executable) then
      Result := 'Cannot verify the registered Guidecast version. Repair the installation before continuing.';
    if Result <> '' then
      Exit;
  end;
  if not StrToVersion('{#FileVersion}', Candidate) then
    Result := 'Cannot verify this installer version. Keep your current installation.'
  else if FileExists(Executable) then
  begin
    if not GetPackedVersion(Executable, Previous) then
      Result := 'Cannot verify the existing Guidecast version. Keep your current installation.'
    else if ComparePackedVersion(Previous, Candidate) > 0 then
    begin
      Log('Guidecast downgrade refused.');
      Result := 'A newer Guidecast version is already installed. Keep it to protect your library.';
    end;
  end;
end;
