#ifndef InnoWOFIncluded
#define public InnoWOFIncluded

[CustomMessages]
; InnoWOF.iss | SPDX-License-Identifier: MIT
; Reusable Inno Setup 7.1.x include. Windows 10 / Server 2016 or newer, NTFS.
;
; Put this file next to your installer script. Add the include on its own line
; before your own [Code] section. Mark the application payload entries as shown below.
;
;   #include "InnoWOF.iss"
;   [Files]
;   Source: "payload\*"; DestDir: "{app}"; Flags: recursesubdirs; AfterInstall: InnoWOFQueueFile
;
; Embedded wildcards queue each destination, including renamed files and files from
; selected components. Upgrades can also pick up files Setup kept. If you already use
; AfterInstall, call InnoWOFQueueFile there. For external wildcards, extracted archives,
; or custom copies, call InnoWOFQueuePath(ExpandedFileName, Is64BitInstallMode) for each
; destination. For system-directory entries marked 64bit, pass True. For 32bit, pass False.
; Skip temporary files and restartreplace entries. Until reboot, a pending replacement
; can still point to the old file.
;
; Setup tries LZX at ssPostInstall, after normal [Run] entries and before Finished.
; Use postinstall to launch your app after compression. Each path is handled once,
; and files already using LZX are skipped. Progress updates between files, so it
; can pause on a large one. Use /LOG for a summary and per-file errors.
;
; Sources
; https://learn.microsoft.com/windows/win32/api/wofapi/nf-wofapi-wofsetfiledatalocation
; https://learn.microsoft.com/windows-hardware/drivers/ifs/fsctl-get-external-backing
; https://learn.microsoft.com/windows/win32/api/winioctl/ni-winioctl-fsctl_get_retrieval_pointers
; https://jrsoftware.org/ishelp/topic_scriptinstall.htm
; https://jrsoftware.org/ishelp/topic_scriptevents.htm

InnoWOFPageTitle=Compressing installed files
InnoWOFPageDescription=Setup is reducing the space the installed files use on disk.
InnoWOFFileCount=%1 of %2 files processed

[Code]
type
  TInnoWOFFileInfo = record
    Algorithm, Flags: Cardinal;
  end;
  TInnoWOFAttributeInfo = record
    Attributes, ReparseTag: Cardinal;
  end;
  TInnoWOFBackingInfo = record
    Version, Provider, FileVersion, Algorithm, Flags: Cardinal;
    // WIM provider information is larger than the file provider's five fields.
    Reserved: array[0..6] of Cardinal;
  end;
  TInnoWOFExtentInfo = record
    Count, Padding: Cardinal;
    StartingVCN, NextVCN, LCN: Int64;
  end;
  TInnoWOFResult = (innoWOFApplied, innoWOFAlreadyLzx, innoWOFNoSavings, innoWOFSkipped);

const
  InnoWOFFileProvider     = 2;
  InnoWOFLzxAlgorithm     = 1;
  InnoWOFNotBeneficial    = $80070158;  // HRESULT_FROM_WIN32(ERROR_COMPRESSION_NOT_BENEFICIAL)
  InnoWOFGenericRead      = $80000000;
  InnoWOFShareRead        = 1;
  InnoWOFOpenExisting     = 3;
  InnoWOFOpenReparsePoint = $00200000;
  InnoWOFAttributeTagInfo = 9;
  InnoWOFGetBacking       = $00090310;  // FSCTL_GET_EXTERNAL_BACKING
  InnoWOFGetExtents       = $00090073;  // FSCTL_GET_RETRIEVAL_POINTERS
  InnoWOFEndOfFile        = 38;
  InnoWOFExtentProbeLimit = 4096;
  InnoWOFUpdateIntervalMs = 100;
  InnoWOFNotBacked        = 342;  // ERROR_OBJECT_NOT_EXTERNALLY_BACKED
  InnoWOFInvalidFunction  = 1;
  InnoWOFNotSupported     = 50;
  InnoWOFReparseAttribute = $400;
  InnoWOFReparseTag       = $80000017;

var
  InnoWOFFiles: TStringList;
  InnoWOFPage: TOutputProgressWizardPage;

function InnoWOFOpenFile(Name: String; Access, Share: Cardinal; Security: NativeInt;
  Disposition, Flags: Cardinal; Template: NativeInt): NativeInt;
  external 'CreateFileW@kernel32.dll stdcall setuponly';
function InnoWOFReadTag(Handle: NativeInt; InfoClass: Integer;
  var Info: TInnoWOFAttributeInfo; Size: Cardinal): BOOL;
  external 'GetFileInformationByHandleEx@kernel32.dll stdcall setuponly';
function InnoWOFQueryBacking(Handle: NativeInt; Code: Cardinal; Input: NativeInt; InputSize: Cardinal;
  var Output: TInnoWOFBackingInfo; OutputSize: Cardinal; var BytesReturned: Cardinal; Overlapped: NativeInt): BOOL;
  external 'DeviceIoControl@kernel32.dll stdcall setuponly';
function InnoWOFGetSize(Handle: NativeInt; var Size: Int64): BOOL;
  external 'GetFileSizeEx@kernel32.dll stdcall setuponly';
function InnoWOFQueryExtents(Handle: NativeInt; Code: Cardinal; var StartingVCN: Int64; InputSize: Cardinal;
  var Output: TInnoWOFExtentInfo; OutputSize: Cardinal; var BytesReturned: Cardinal; Overlapped: NativeInt): BOOL;
  external 'DeviceIoControl@kernel32.dll stdcall setuponly';
function InnoWOFTicks: Int64;
  external 'GetTickCount64@kernel32.dll stdcall setuponly';
function InnoWOFCloseFile(Handle: NativeInt): BOOL;
  external 'CloseHandle@kernel32.dll stdcall setuponly';
function InnoWOFSetFileData(Handle: NativeInt; Provider: Cardinal;
  var Info: TInnoWOFFileInfo; Size: Cardinal): Cardinal;
  external 'WofSetFileDataLocation@{sys}\wofutil.dll stdcall delayload setuponly';

procedure InnoWOFQueuePath(const FileName: String; const Path64Bit: Boolean);
var
  Path: String;
begin
  Path := PathNormalizeSlashes(FileName);
  if (Copy(Path, 1, 2) <> '\\') and
     not (PathIsRooted(Path) and (Copy(Path, 2, 2) = ':\')) then
  begin
    Log('InnoWOF: expected an absolute destination, skipping "' + FileName + '"');
    Exit;
  end;

  if InnoWOFFiles = nil then InnoWOFFiles := TStringList.Create;
  InnoWOFFiles.Add(ApplyPathRedirRulesForCurrentProcess(Path64Bit, Path));
end;

procedure InnoWOFQueueFile;
begin
  InnoWOFQueuePath(ExpandConstant(CurrentFileName), Is64BitInstallMode);
end;

function InnoWOFHasNoDataExtents(Handle: NativeInt): Boolean;
var
  Size, StartingVCN: Int64;
  Extents: TInnoWOFExtentInfo;
  BytesReturned: Cardinal;
begin
  Result := False;
  if not InnoWOFGetSize(Handle, Size) then Exit;
  // Only probe likely resident streams. Larger files go straight to WOF.
  if Size > InnoWOFExtentProbeLimit then Exit;
  if Size = 0 then
  begin
    Result := True;
    Exit;
  end;

  // EOF at virtual cluster zero means there are no data extents to reclaim.
  StartingVCN := 0;
  if not InnoWOFQueryExtents(Handle, InnoWOFGetExtents, StartingVCN, SizeOf(StartingVCN),
    Extents, SizeOf(Extents), BytesReturned, 0) then
    Result := DLLGetLastError = InnoWOFEndOfFile;
end;

function InnoWOFCompressFile(const FileName: String): TInnoWOFResult;
var
  Handle: NativeInt;
  Attributes: TInnoWOFAttributeInfo;
  Compression: TInnoWOFFileInfo;
  Backing: TInnoWOFBackingInfo;
  Status, BytesReturned: Cardinal;
begin
  Result := innoWOFSkipped;
  Handle := InnoWOFOpenFile(FileName, InnoWOFGenericRead, InnoWOFShareRead, 0,
    InnoWOFOpenExisting, InnoWOFOpenReparsePoint, 0);
  if Handle = -1 then
  begin
    Log(Format('InnoWOF: could not open %s (Windows error %d)', [FileName, DLLGetLastError]));
    Exit;
  end;

  try
    if not InnoWOFReadTag(Handle, InnoWOFAttributeTagInfo, Attributes, SizeOf(Attributes)) then
    begin
      Log(Format('InnoWOF: could not read attributes of %s (Windows error %d)', [FileName, DLLGetLastError]));
      Exit;
    end;

    if ((Attributes.Attributes and InnoWOFReparseAttribute) <> 0) and
       (Attributes.ReparseTag <> InnoWOFReparseTag) then
    begin
      Log('InnoWOF: skipping reparse point ' + FileName);
      Exit;
    end;

    if InnoWOFQueryBacking(Handle, InnoWOFGetBacking, 0, 0, Backing, SizeOf(Backing), BytesReturned, 0) then
    begin
      if (BytesReturned < 16) or (Backing.Version <> 1) or (Backing.Provider <> InnoWOFFileProvider) or
         (Backing.FileVersion > 1) or ((Backing.FileVersion = 1) and (BytesReturned < 20)) then
      begin
        Log('InnoWOF: preserving other external backing on ' + FileName);
        Exit;
      end;

      if Backing.Algorithm = InnoWOFLzxAlgorithm then
      begin
        Result := innoWOFAlreadyLzx;
        Exit;
      end;
    end
    else
    begin
      Status := DLLGetLastError;
      if Status = InnoWOFNotBacked then
      begin
        if InnoWOFHasNoDataExtents(Handle) then
        begin
          Result := innoWOFNoSavings;
          Exit;
        end;
      end
      // An unattached volume can reject the query. Let WOF try normal compression there.
      else if (Status <> InnoWOFInvalidFunction) and (Status <> InnoWOFNotSupported) then
      begin
        Log(Format('InnoWOF: could not determine backing on %s (Windows error %d)', [FileName, Status]));
        Exit;
      end;
    end;

    Compression.Algorithm := InnoWOFLzxAlgorithm;
    Compression.Flags := 0;
    Status := InnoWOFSetFileData(Handle, InnoWOFFileProvider, Compression, SizeOf(Compression));
    case Status of
      0: Result := innoWOFApplied;
      InnoWOFNotBeneficial: Result := innoWOFNoSavings;
    else
      Log(Format('InnoWOF: %s returned HRESULT 0x%.8x', [FileName, Status]));
    end;
  finally
    InnoWOFCloseFile(Handle);
  end;
end;

procedure InnoWOFRemoveDuplicates;
var
  SortedPaths: TStringList;
  I, Match, Kept: Integer;
  Seen: array of Boolean;
  Path: String;
begin
  if InnoWOFFiles.Count < 2 then Exit;

  SortedPaths := TStringList.Create;
  try
    SortedPaths.Assign(InnoWOFFiles);
    SortedPaths.CaseSensitive := True;
    SortedPaths.Duplicates := dupAccept;
    SortedPaths.Sorted := True;
    SetArrayLength(Seen, SortedPaths.Count);
    Kept := 0;
    for I := 0 to InnoWOFFiles.Count - 1 do
    begin
      Path := InnoWOFFiles[I];
      // Find locates the first linguistic match. The sorted copy also contains
      // this exact UTF-16 spelling, even when NTFS stores several in that group.
      SortedPaths.Find(Path, Match);
      while SortedPaths[Match] <> Path do Match := Match + 1;
      if not Seen[Match] then
      begin
        Seen[Match] := True;
        if Kept <> I then InnoWOFFiles[Kept] := Path;
        Kept := Kept + 1;
      end;
    end;
    while InnoWOFFiles.Count > Kept do InnoWOFFiles.Delete(InnoWOFFiles.Count - 1);
  finally
    SortedPaths.Free;
  end;
end;

<event('InitializeWizard')>
procedure InnoWOFInitialize;
begin
  InnoWOFPage := CreateOutputProgressPage(CustomMessage('InnoWOFPageTitle'), CustomMessage('InnoWOFPageDescription'));
end;

<event('CurStepChanged')>
procedure InnoWOFAfterInstall(CurStep: TSetupStep);
var
  I, Queued, Total, Applied, AlreadyLzx, NoSavings, Skipped: Integer;
  Tick, NextUpdate: Int64;
  CountFormat, TotalText, Path: String;
begin
  if CurStep <> ssPostInstall then Exit;

  if (InnoWOFFiles = nil) or (InnoWOFFiles.Count = 0) then
  begin
    Log('InnoWOF: no installed files queued.');
    Exit;
  end;

  if (GetWindowsVersion < $0A000000) or not FileExists(ExpandConstant('{sys}\wofutil.dll')) then
  begin
    Log('InnoWOF: Windows file-provider compression is unavailable.');
    Exit;
  end;

  Queued := InnoWOFFiles.Count;
  InnoWOFRemoveDuplicates;
  Total := InnoWOFFiles.Count;
  if Total < Queued then Log(Format('InnoWOF: ignored %d duplicate registration(s).', [Queued - Total]));

  CountFormat := CustomMessage('InnoWOFFileCount');
  TotalText := IntToStr(Total);
  NextUpdate := InnoWOFTicks + InnoWOFUpdateIntervalMs;
  InnoWOFPage.SetText(FmtMessage(CountFormat, ['0', TotalText]), '');
  InnoWOFPage.SetProgress(0, Total);
  Log(Format('InnoWOF: starting compression for %d file(s).', [Total]));
  InnoWOFPage.Show;
  try
    try
      for I := 0 to Total - 1 do
      begin
        Path := InnoWOFFiles[I];
        case InnoWOFCompressFile(Path) of
          innoWOFApplied: Applied := Applied + 1;
          innoWOFAlreadyLzx: AlreadyLzx := AlreadyLzx + 1;
          innoWOFNoSavings: NoSavings := NoSavings + 1;
          innoWOFSkipped: Skipped := Skipped + 1;
        end;

        Tick := InnoWOFTicks;
        if (Tick >= NextUpdate) or (I + 1 = Total) then
        begin
          InnoWOFPage.SetText(FmtMessage(CountFormat, [IntToStr(I + 1), TotalText]), ExtractFileName(Path));
          InnoWOFPage.SetProgress(I + 1, Total);
          NextUpdate := Tick + InnoWOFUpdateIntervalMs;
        end;
      end;
    except
      Log('InnoWOF: stopped compression. ' + GetExceptionMessage);
    end;
  finally
    InnoWOFPage.Hide;
  end;
  Log(Format('InnoWOF: %d applied, %d already LZX, %d without space savings, %d skipped, %d unprocessed.', [Applied,
    AlreadyLzx, NoSavings, Skipped, Total - Applied - AlreadyLzx - NoSavings - Skipped]));
end;

<event('DeinitializeSetup')>
procedure InnoWOFDeinitialize;
begin
  if InnoWOFFiles <> nil then InnoWOFFiles.Free;
end;

#endif
