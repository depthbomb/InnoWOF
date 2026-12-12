; Run through Run.ps1 so each test gets its own payload, install directory and AppId.
#ifndef TestId
  #error Run tests/Run.ps1 to build this installer.
#endif

#include "..\InnoWOF.iss"

[Setup]
AppId=InnoWOF-Test-{#TestId}
AppName=InnoWOF Test {#TestId}
AppVersion={#InnoWOFVersion}
SetupArchitecture={#TestArch}
PrivilegesRequired=lowest
DefaultDirName={src}\app
UsePreviousAppDir=no
UsePreviousTasks=yes
CloseApplications=no
RestartApplications=no
Compression=none
InternalCompressLevel=none
OutputDir={#TestDir}
OutputBaseFilename=install

; A nested include must leave the first copy's version and declarations alone.
#define public InnoWOFVersion "guard-check"
#include "..\InnoWOF.iss"
#if InnoWOFVersion != "guard-check"
  #error The second include changed InnoWOFVersion.
#endif

[Files]
Source: "{#TestDir}\payload\*"; DestDir: "{app}"; Flags: recursesubdirs onlyifdoesntexist; AfterInstall: InnoWOFQueueFile
Source: "{#TestDir}\source.bin"; DestDir: "{app}"; DestName: "renamed.bin"; Flags: onlyifdoesntexist; AfterInstall: QueueRenamed
Source: "{#TestDir}\source.bin"; DestDir: "{app}"; DestName: "manual.bin"; Flags: ignoreversion; AfterInstall: QueueManual
Source: "{#TestDir}\source.bin"; DestDir: "{app}"; DestName: "unmarked.bin"; Flags: onlyifdoesntexist

[Code]
function WofIsExternalFile(Path: String; var Backed: BOOL; var Provider: Cardinal;
  var Info: TInnoWOFFileInfo; var Size: Cardinal): Cardinal;
  external 'WofIsExternalFile@{sys}\wofutil.dll stdcall setuponly';

procedure QueueRenamed;
begin
  InnoWOFQueueFile;
  InnoWOFQueueFile;
end;

procedure QueueManual;
begin
  // A bad destination or a failed open must not stop the next valid registration.
  InnoWOFQueuePath(ExpandConstant('{app}\unmarked.bin') + #0 + 'suffix', Is64BitInstallMode);
  InnoWOFQueuePath(ExpandConstant('{app}\missing.bin'), Is64BitInstallMode);
  InnoWOFQueuePath(ExpandConstant('{src}\source.bin'), Is64BitInstallMode);
  InnoWOFQueuePath(ExpandConstant('{app}\manual.bin'), Is64BitInstallMode);
  InnoWOFQueuePath(ExpandConstant('{app}\renamed.bin'), Is64BitInstallMode);
end;

procedure CheckFile(const Name: String; ExpectLzx: Boolean);
var
  Backed: BOOL;
  Provider, Size, Status: Cardinal;
  Info: TInnoWOFFileInfo;
begin
  Size := SizeOf(Info);
  Status := WofIsExternalFile(ExpandConstant('{app}\') + Name, Backed, Provider, Info, Size);
  if Status <> 0 then
    RaiseException(Format('Could not check %s (HRESULT 0x%.8x)', [Name, Status]));

  if ExpectLzx then
  begin
    if not Boolean(Backed) or (Provider <> 2) or (Size <> SizeOf(Info)) or (Info.Algorithm <> 1) then
      RaiseException('Expected LZX on ' + Name);
  end
  else if Backed then
    RaiseException('Unexpected backing on ' + Name);
end;

procedure CurStepChanged(Step: TSetupStep);
var
  Enabled, Retained: Boolean;
begin
  if Step <> ssPostInstall then Exit;

  Enabled := ExpandConstant('{param:Enabled|0}') = '1';
  Retained := ExpandConstant('{param:Retained|0}') = '1';
  CheckFile('sub\payload.bin', Enabled or Retained);
  CheckFile('renamed.bin', Enabled or Retained);
  CheckFile('manual.bin', Enabled);
  CheckFile('unmarked.bin', False);
  CheckFile('empty.bin', False);
  CheckFile('tiny.bin', False);
  Log('InnoWOF test checks passed.');
end;
