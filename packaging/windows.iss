#define Version "0.7.0"
[Setup]
AppId={{7872D32E-79D3-418A-AF29-81D921CE5244}
AppName=AirDesk
AppVersion={#Version}
AppPublisher=QG-gandaofu
AppPublisherURL=https://github.com/QG-gandaofu/AirDesk
AppSupportURL=https://github.com/QG-gandaofu/AirDesk/issues
DefaultDirName={localappdata}\Programs\AirDesk
DefaultGroupName=AirDesk
DisableProgramGroupPage=yes
PrivilegesRequired=lowest
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
AppMutex=AirDesk.QG-gandaofu.Desktop
CloseApplications=no
RestartApplications=no
SetupIconFile=..\air_desk\windows\runner\resources\app_icon.ico
UninstallDisplayIcon={app}\AirDesk.exe
OutputDir=..\dist
OutputBaseFilename=AirDesk-{#Version}-Windows-x64-Setup
Compression=lzma2
SolidCompression=yes
WizardStyle=modern
VersionInfoVersion={#Version}.0

[Tasks]
Name: desktopicon; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"; Flags: unchecked
[Files]
Source: "..\dist\AirDesk-Windows-x64\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs
[Icons]
Name: "{group}\AirDesk"; Filename: "{app}\AirDesk.exe"
Name: "{group}\Calibration"; Filename: "{app}\tools\calibrate.html"
Name: "{autodesktop}\AirDesk"; Filename: "{app}\AirDesk.exe"; Tasks: desktopicon
[Run]
Filename: "{app}\AirDesk.exe"; Description: "{cm:LaunchProgram,AirDesk}"; Flags: nowait postinstall skipifsilent
