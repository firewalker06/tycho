[Setup]
AppId=Tycho
AppName=Tycho
AppVersion=0.18.0
DefaultDirName={localappdata}\Programs\Tycho
PrivilegesRequired=lowest
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
OutputDir=..\..\dist
OutputBaseFilename=Tycho-v0.18.0-windows-x64
UninstallDisplayIcon={app}\tycho.exe
WizardStyle=modern

[Files]
Source: "..\..\build\tycho.exe"; DestDir: "{app}"; Flags: ignoreversion
Source: "..\..\build\libssl-*.dll"; DestDir: "{app}"; Flags: ignoreversion
Source: "..\..\build\libcrypto-*.dll"; DestDir: "{app}"; Flags: ignoreversion
Source: "..\..\build\libsqlite3-*.dll"; DestDir: "{app}"; Flags: ignoreversion
