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
function PrepareToInstall(var NeedsRestart: Boolean): String;
var
  Previous, Candidate: Int64;
begin
  Result := '';
  if not StrToVersion('{#FileVersion}', Candidate) then
    Result := 'Cannot verify this installer version. Keep your current installation.'
  else if FileExists(ExpandConstant('{app}\guidecast.exe')) then
  begin
    if not GetPackedVersion(ExpandConstant('{app}\guidecast.exe'), Previous) then
      Result := 'Cannot verify the existing Guidecast version. Keep your current installation.'
    else if ComparePackedVersion(Previous, Candidate) > 0 then
    begin
      Log('Guidecast downgrade refused.');
      Result := 'A newer Guidecast version is already installed. Keep it to protect your library.';
    end;
  end;
end;
