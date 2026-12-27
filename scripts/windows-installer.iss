; Supply BundleDir, OutputDir, AppVersion and FullVersion from build-windows.ps1.
; The signed installer is the update artifact; the portable ZIP stays separate.
[Setup]
AppId={{E57CD1A2-A7D6-4EC3-B74B-12B927D88716}
AppName=Oksana VPN
AppVersion={#AppVersion}
AppPublisher=Oksana VPN
; Authenticode signs these product-specific version resources. The app verifies
; the full version (including Flutter build) and installer identity before launch.
VersionInfoProductName=Oksana VPN Client Setup
VersionInfoDescription=Oksana VPN Client x64 Installer
VersionInfoOriginalFileName=oksana-vpn-windows-x64-setup.exe
VersionInfoProductTextVersion={#FullVersion}
DefaultDirName={localappdata}\Programs\Oksana VPN
DefaultGroupName=Oksana VPN
PrivilegesRequired=lowest
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
OutputDir={#OutputDir}
OutputBaseFilename=oksana-vpn-windows-x64-setup
Compression=lzma2
SolidCompression=yes
WizardStyle=modern
CloseApplications=no
UsePreviousAppDir=yes
RestartApplications=no
UninstallDisplayIcon={app}\oksana_vpn_desktop.exe
DisableProgramGroupPage=yes

[Files]
Source: "{#BundleDir}\oksana_maintenance.exe"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#BundleDir}\*"; Excludes: "oksana_maintenance.exe"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{autoprograms}\Oksana VPN"; Filename: "{app}\oksana_vpn_desktop.exe"
Name: "{autodesktop}\Oksana VPN"; Filename: "{app}\oksana_vpn_desktop.exe"; Tasks: desktopicon

[Tasks]
Name: "desktopicon"; Description: "Create a desktop shortcut"; Flags: unchecked

[Run]
Filename: "{app}\oksana_vpn_desktop.exe"; Description: "Launch Oksana VPN"; Flags: nowait postinstall skipifsilent

[Code]
const
  RunKey = 'Software\Microsoft\Windows\CurrentVersion\Run';
  OwnerKey = 'Software\Oksana VPN\Startup';
  ValueName = 'Oksana VPN';

  BusyMessage = 'Disconnect VPN and quit Oksana VPN from the tray. Close programs using the installation folder and retry. If an older helper remains, restart Windows after disconnecting and retry before reconnecting.';

function FilesReady(Guard: String): Boolean;
var
  Code: Integer;
begin
  Result := Exec(Guard, '"' + ExpandConstant('{app}') + '"', ExpandConstant('{tmp}'),
                 SW_HIDE, ewWaitUntilTerminated, Code) and (Code = 0);
end;

function PrepareToInstall(var NeedsRestart: Boolean): String;
begin
  Result := BusyMessage;
  ExtractTemporaryFile('oksana_maintenance.exe');
  if FilesReady(ExpandConstant('{tmp}\oksana_maintenance.exe')) then Result := '';
end;

function InitializeUninstall(): Boolean;
begin
  Result := FilesReady(ExpandConstant('{app}\oksana_maintenance.exe'));
  if not Result then SuppressibleMsgBox(BusyMessage, mbError, MB_OK, IDOK);
end;

procedure CurUninstallStepChanged(Step: TUninstallStep);
var
  Expected, Registered, Owner: String;
begin
  if Step <> usPostUninstall then Exit;
  Expected := '"' + ExpandConstant('{app}\oksana_vpn_desktop.exe') + '"';
  if RegQueryStringValue(HKCU, OwnerKey, ValueName, Owner) and
     (Owner = Expected) then begin
    if RegQueryStringValue(HKCU, RunKey, ValueName, Registered) and
       (Registered = Expected) then
      RegDeleteValue(HKCU, RunKey, ValueName);
    RegDeleteValue(HKCU, OwnerKey, ValueName);
  end;
end;
