; f_clinet Windows installer (Inno Setup 6).
; ASCII only: keeps the script readable regardless of the host code page.
;
; Build it through scripts/package.ps1, which passes:
;   /DSourceDir=<Release bundle dir>
;   /DModelsDir=<staged models dir>  (with manifest.json, default model = packaged model)
;   /DMyAppVersion=<version from apps/shell/pubspec.yaml>
;   /DIncludeModels=1|0
;   /O<artifacts dir>

#ifndef MyAppName
  #define MyAppName "f_clinet"
#endif
#ifndef MyAppVersion
  #define MyAppVersion "0.1.0"
#endif
#ifndef MyAppExeName
  #define MyAppExeName "f_clinet.exe"
#endif
#ifndef SourceDir
  #define SourceDir "..\apps\shell\build\windows\x64\runner\Release"
#endif
#ifndef ModelsDir
  #define ModelsDir "..\models"
#endif
#ifndef OutputDir
  #define OutputDir "..\artifacts"
#endif
#ifndef IncludeModels
  #define IncludeModels "1"
#endif

[Setup]
AppId={{6F1B7C24-9A3E-4C58-8C2D-2E9F0A1B3D47}
AppName={#MyAppName}
AppVersion={#MyAppVersion}
AppVerName={#MyAppName} {#MyAppVersion}
AppPublisher=f_clinet
DefaultDirName={autopf}\{#MyAppName}
DefaultGroupName={#MyAppName}
DisableProgramGroupPage=yes
; Program Files by default; per-user install stays available for local smoke tests:
;   f_clinet-<ver>-setup.exe /CURRENTUSER /DIR=%TEMP%\f_clinet-smoke /VERYSILENT
PrivilegesRequired=admin
PrivilegesRequiredOverridesAllowed=commandline dialog
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
OutputDir={#OutputDir}
OutputBaseFilename=f_clinet-{#MyAppVersion}-setup
; The GGUF is already compressed; a light pass keeps packaging time sane.
Compression=lzma2/fast
SolidCompression=no
WizardStyle=modern
UninstallDisplayIcon={app}\{#MyAppExeName}
UninstallDisplayName={#MyAppName} {#MyAppVersion}

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"

[Files]
Source: "{#SourceDir}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs
#ifdef CrtDir
Source: "{#CrtDir}\*.dll"; DestDir: "{app}"; Flags: ignoreversion
#endif
#if IncludeModels != "0"
Source: "{#ModelsDir}\manifest.json"; DestDir: "{app}\models"; Flags: ignoreversion
Source: "{#ModelsDir}\*.gguf"; DestDir: "{app}\models"; Flags: ignoreversion skipifsourcedoesntexist
#endif

[Icons]
Name: "{group}\{#MyAppName}"; Filename: "{app}\{#MyAppExeName}"
Name: "{group}\{cm:UninstallProgram,{#MyAppName}}"; Filename: "{uninstallexe}"
Name: "{autodesktop}\{#MyAppName}"; Filename: "{app}\{#MyAppExeName}"; Tasks: desktopicon

[Run]
Filename: "{app}\{#MyAppExeName}"; Description: "{cm:LaunchProgram,{#MyAppName}}"; Flags: nowait postinstall skipifsilent
