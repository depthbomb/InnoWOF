#ifndef InnoWOFIncluded
#if Ver < EncodeVer(7, 0, 0)
  #error InnoWOF requires Inno Setup 7 for NativeInt and system path redirection.
#endif

#define public InnoWOFIncluded
#define public InnoWOFVersion "1.0.0"

[CustomMessages]
; InnoWOF.iss | SPDX-License-Identifier: MIT
; Inno Setup 7.1.x | NTFS | Windows 10 / Server 2016 or newer
;
; Save this file beside your script and include it before [Code]. For an opt-in checkbox,
; define InnoWOFCompressionTask before the include.
;
;   #include "InnoWOF.iss"
;   [Files]
;   Source: "payload\*"; DestDir: "{app}"; Flags: recursesubdirs; AfterInstall: InnoWOFQueueFile
;
; Mark payload entries as shown or call InnoWOFQueueFile from an existing AfterInstall.
; Embedded wildcards queue each destination after renames and component selection.
; Upgrades can also queue files Setup kept.
;
; For external wildcards, extracted archives or custom copies, call
; InnoWOFQueuePath(ExpandedFileName, Is64BitInstallMode) per absolute path before ssPostInstall.
; InnoWOFQueueFile uses the install mode. For system-directory overrides, pass True (64bit)
; or False (32bit) to InnoWOFQueuePath. Skip temporary files and restartreplace entries.
; Pending replacements can still point to the old file until reboot.
;
; At ssPostInstall, after normal [Run] entries and before Finished, Setup tries LZX
; once per path and skips existing LZX files. Use postinstall to launch your app afterward.
; Progress updates between files and can pause on large ones. Use /LOG for totals and per-file errors.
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

#ifdef InnoWOFCompressionTask
InnoWOFCompressionTaskCaption=Compress application files to save disk space

[Tasks]
Name: "innowofcompress"; Description: "{cm:InnoWOFCompressionTaskCaption}"; Flags: unchecked
#endif

[Code]
type
  TInnoWOFEntry = record
    Path: String;
    Path64Bit: Boolean;
  end;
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
  InnoWOFXpress16K        = 3;  // Highest defined file-provider algorithm.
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
  InnoWOFFiles: array of TInnoWOFEntry;
  InnoWOFCount: Integer;

function InnoWOFHashData(Data: String; ByteCount: Cardinal; var Hash: Cardinal; HashSize: Cardinal): Integer;
  external 'HashData@shlwapi.dll stdcall delayload setuponly';
function InnoWOFOpenFile(Name: String; Access, Share: Cardinal; Security: NativeInt;
  Disposition, Flags: Cardinal; Template: NativeInt): NativeInt;
  external 'CreateFileW@kernel32.dll stdcall setuponly';
function InnoWOFReadTag(Handle: NativeInt; InfoClass: Integer;
  var Info: TInnoWOFAttributeInfo; Size: Cardinal): BOOL;
  external 'GetFileInformationByHandleEx@kernel32.dll stdcall setuponly';
function InnoWOFGetVolumeInfo(Handle, VolumeName: NativeInt; VolumeNameSize: Cardinal;
  SerialNumber, MaxComponentLength, Flags: NativeInt; FileSystem: String; FileSystemSize: Cardinal): BOOL;
  external 'GetVolumeInformationByHandleW@kernel32.dll stdcall setuponly';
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

function InnoWOFIsAbsoluteFile(const Path: String): Boolean;
var
  Drive, Name: String;
begin
  Result := False;
  if (Pos(#0, Path) <> 0) or PathStartsWith(Path, '\\.\', False) then Exit;

  // Check the root before expansion can turn a relative path into an absolute one.
  Drive := ExtractFileDrive(Path);
  if (Drive = '') or (Length(Path) <= Length(Drive) + 1) or (Path[Length(Drive) + 1] <> '\') then Exit;

  Name := ExtractFileName(Path);
  if (Name = '') or PathHasInvalidCharacters(Name, False) then Exit;

  // Validate without the extended-length prefix, which contains a literal '?'.
  if PathStartsWith(Drive, '\\?\Volume{', True) then
    Result := not PathHasInvalidCharacters(Copy(Path, 5, Length(Path)), False)
  else
    Result := not PathHasInvalidCharacters(PathConvertSuperToNormal(ExpandFileName(Path)), True);
end;

function InnoWOFResolvePath(const Entry: TInnoWOFEntry): String;
var
  Path: String;
begin
  Result := '';
  try
    // Plain drive paths can go straight to Setup's path expansion and redirection.
    Path := Entry.Path;
    if (Copy(Path, 2, 2) <> ':\') or PathHasInvalidCharacters(Path, True) or (ExtractFileName(Path) = '') then
    begin
      Path := PathNormalizeSlashes(Path);
      if not InnoWOFIsAbsoluteFile(Path) then
      begin
        if Pos(#0, Entry.Path) <> 0 then
          Log('InnoWOF: skipping a destination containing a null character.')
        else
          Log('InnoWOF: expected an absolute file path, skipping "' + Entry.Path + '"');
        Exit;
      end;
    end;

    Result := ApplyPathRedirRulesForCurrentProcess(Entry.Path64Bit, Path);
  except
    Log('InnoWOF: could not resolve destination "' + Entry.Path + '": ' + GetExceptionMessage);
  end;
end;

procedure InnoWOFQueuePath(const FileName: String; const Path64Bit: Boolean);
begin
  // Defer path resolution until we know the final task selection at ssPostInstall.
  if InnoWOFCount = GetArrayLength(InnoWOFFiles) then
    SetArrayLength(InnoWOFFiles, 2 * InnoWOFCount + 32);

  InnoWOFFiles[InnoWOFCount].Path := FileName;
  InnoWOFFiles[InnoWOFCount].Path64Bit := Path64Bit;
  InnoWOFCount := InnoWOFCount + 1;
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

function InnoWOFIsSupportedBacking(const Backing: TInnoWOFBackingInfo; BytesReturned: Cardinal): Boolean;
begin
  // FILE_PROVIDER_EXTERNAL_INFO_V0 ends after Algorithm. V1 adds Flags.
  Result := (BytesReturned >= 16) and (Backing.Version = 1) and
    (Backing.Provider = InnoWOFFileProvider) and (Backing.Algorithm <= InnoWOFXpress16K) and
    ((Backing.FileVersion = 0) or
     ((Backing.FileVersion = 1) and (BytesReturned >= 20) and (Backing.Flags = 0)));
end;

function InnoWOFIsNtfs(Handle: NativeInt): Boolean;
var
  FileSystem: String;
begin
  // Query the open file so mounted volumes use their own file system.
  FileSystem := StringOfChar(#0, 32);
  Result := InnoWOFGetVolumeInfo(Handle, 0, 0, 0, 0, 0, FileSystem, Length(FileSystem));
  if Result then Result := Copy(FileSystem, 1, 5) = 'NTFS'#0;
end;

function InnoWOFCompressFile(const FileName: String): TInnoWOFResult;
var
  Handle: NativeInt;
  Attributes: TInnoWOFAttributeInfo;
  Compression: TInnoWOFFileInfo;
  Backing: TInnoWOFBackingInfo;
  ErrorCode, Status, BytesReturned: Cardinal;
  Backed: Boolean;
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
    Backed := InnoWOFQueryBacking(Handle, InnoWOFGetBacking, 0, 0, Backing, SizeOf(Backing), BytesReturned, 0);
    if Backed then
    begin
      if not InnoWOFIsSupportedBacking(Backing, BytesReturned) then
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
      ErrorCode := DLLGetLastError;
      if (ErrorCode = InnoWOFInvalidFunction) or (ErrorCode = InnoWOFNotSupported) then
      begin
        // NTFS can reject the first query before the WOF filter attaches.
        if not InnoWOFIsNtfs(Handle) then
        begin
          Log('InnoWOF: could not confirm NTFS, skipping ' + FileName);
          Exit;
        end;
      end
      else if ErrorCode <> InnoWOFNotBacked then
      begin
        Log(Format('InnoWOF: could not determine backing on %s (Windows error %d)', [FileName, ErrorCode]));
        Exit;
      end;
    end;

    if not InnoWOFReadTag(Handle, InnoWOFAttributeTagInfo, Attributes, SizeOf(Attributes)) then
    begin
      Log(Format('InnoWOF: could not read attributes of %s (Windows error %d)', [FileName, DLLGetLastError]));
      Exit;
    end;

    if ((Attributes.Attributes and InnoWOFReparseAttribute) <> 0) and
       (not Backed or (Attributes.ReparseTag <> InnoWOFReparseTag)) then
    begin
      Log('InnoWOF: skipping reparse point ' + FileName);
      Exit;
    end;

    if not Backed and InnoWOFHasNoDataExtents(Handle) then
    begin
      Result := innoWOFNoSavings;
      Exit;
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

function InnoWOFPrepareFiles: Integer;
var
  Slots: array of String;
  Capacity, I, Slot, Invalid, Duplicates: Integer;
  Hash, HashSize: Cardinal;
  Path, PreviousPath: String;
begin
  Result := 0;
  if InnoWOFCount = 0 then Exit;

  if InnoWOFCount = 1 then
  begin
    Path := InnoWOFResolvePath(InnoWOFFiles[0]);
    if Path <> '' then
    begin
      InnoWOFFiles[0].Path := Path;
      Result := 1;
    end;
    Exit;
  end;

  Capacity := InnoWOFCount * 2 + 1;
  SetArrayLength(Slots, Capacity);
  HashSize := SizeOf(Hash);

  for I := 0 to InnoWOFCount - 1 do
  begin
    Path := InnoWOFResolvePath(InnoWOFFiles[I]);
    if Path = '' then
    begin
      Invalid := Invalid + 1;
      Continue;
    end;

    // Hash UTF-16 bytes and compare exact paths to preserve case and registration order.
    if Path = PreviousPath then Continue;
    PreviousPath := Path;

    if InnoWOFHashData(Path, Length(Path) * 2, Hash, HashSize) <> 0 then
      RaiseException('Could not hash queued path ' + Path);

    Slot := Hash mod Cardinal(Capacity);
    while (Slots[Slot] <> '') and (Slots[Slot] <> Path) do
      Slot := (Slot + 1) mod Capacity;

    if Slots[Slot] = '' then
    begin
      Slots[Slot] := Path;
      InnoWOFFiles[Result].Path := Path;
      Result := Result + 1;
    end;
  end;

  Duplicates := InnoWOFCount - Invalid - Result;
  if Duplicates > 0 then Log(Format('InnoWOF: ignored %d duplicate registration(s).', [Duplicates]));
end;

function InnoWOFShouldCompress: Boolean;
begin
  Result := False;
#ifdef InnoWOFCompressionTask
  if not WizardIsTaskSelected('innowofcompress') then
  begin
    Log('InnoWOF: compression task not selected.');
    Exit;
  end;
#endif

  if (GetWindowsVersion < $0A000000) or not FileExists(ExpandConstant('{sys}\wofutil.dll')) then
  begin
    Log('InnoWOF: Windows file-provider compression is unavailable.');
    Exit;
  end;

  Result := True;
end;

procedure InnoWOFCompressQueue;
var
  Page: TOutputProgressWizardPage;
  I, Total, Prepared, Applied, AlreadyLzx, NoSavings, Skipped: Integer;
  Tick, NextUpdate: Int64;
  CountFormat, TotalText, Path: String;
begin
  Total := InnoWOFCount;
  try
    // Pascal Script writes partial function results to the assignment target on exceptions.
    Prepared := InnoWOFPrepareFiles;
    Total := Prepared;
    if Total = 0 then
    begin
      Log('InnoWOF: no installed files queued.');
      Exit;
    end;

    Page := CreateOutputProgressPage(CustomMessage('InnoWOFPageTitle'), CustomMessage('InnoWOFPageDescription'));
    CountFormat := CustomMessage('InnoWOFFileCount');
    TotalText := IntToStr(Total);
    NextUpdate := InnoWOFTicks + InnoWOFUpdateIntervalMs;
    Page.SetText(FmtMessage(CountFormat, ['0', TotalText]), '');
    Page.SetProgress(0, Total);
    Log(Format('InnoWOF: starting compression for %d file(s).', [Total]));
    Page.Show;
    try
      for I := 0 to Total - 1 do
      begin
        Path := InnoWOFFiles[I].Path;
        case InnoWOFCompressFile(Path) of
          innoWOFApplied: Applied := Applied + 1;
          innoWOFAlreadyLzx: AlreadyLzx := AlreadyLzx + 1;
          innoWOFNoSavings: NoSavings := NoSavings + 1;
          innoWOFSkipped: Skipped := Skipped + 1;
        end;

        Tick := InnoWOFTicks;
        if (Tick >= NextUpdate) or (I + 1 = Total) then
        begin
          Page.SetText(FmtMessage(CountFormat, [IntToStr(I + 1), TotalText]), ExtractFileName(Path));
          Page.SetProgress(I + 1, Total);
          NextUpdate := Tick + InnoWOFUpdateIntervalMs;
        end;
      end;
    finally
      Page.Hide;
    end;
  except
    Log('InnoWOF: stopped compression. ' + GetExceptionMessage);
  end;

  Log(Format('InnoWOF: %d applied, %d already LZX, %d without space savings, %d skipped, %d unprocessed.', [Applied,
    AlreadyLzx, NoSavings, Skipped, Total - Applied - AlreadyLzx - NoSavings - Skipped]));
end;

<event('CurStepChanged')>
procedure InnoWOFAfterInstall(CurStep: TSetupStep);
begin
  if CurStep <> ssPostInstall then Exit;

  try
    if InnoWOFShouldCompress then InnoWOFCompressQueue;
  finally
    SetArrayLength(InnoWOFFiles, 0);
    InnoWOFCount := 0;
  end;
end;

#endif
