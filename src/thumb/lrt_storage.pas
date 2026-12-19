unit lrt_storage;

{$mode objfpc}{$H+}

interface

uses
  SysUtils, lr_model, lrt_model;

type
  TExternalRemoveSummary = record
    RemovedFiles: SizeUInt;
    MissingFiles: SizeUInt;
    RemovedDirs: SizeUInt;
    FreedBytes: QWord;
  end;

function ResolveStorageKind(
  Mode: TStorageMode;
  ByteSize, InlineThreshold: SizeUInt
): TStorageKind;
function BuildThumbRelPath(
  const Sha256: string;
  MaxSize: Cardinal;
  Fmt: TThumbFormat
): string;
function ResolveExternalPath(const DataDir, RelPath: string): string;
procedure WriteFileAtomic(const DestPath: string; const Data: TBytes);
function RemoveExternalFile(const FullPath: string): Boolean;
function SafeFileSize(const Path: string): QWord;
function PruneEmptyParentDirs(const StartDir, StopAtDir: string): SizeUInt;
function RemoveExternalRelPaths(
  const DataDir: string;
  const RelPaths: TStringArray
): TExternalRemoveSummary;

implementation

uses
  Classes, BaseUnix, lr_os;

function ResolveStorageKind(
  Mode: TStorageMode;
  ByteSize, InlineThreshold: SizeUInt
): TStorageKind;
begin
  case Mode of
    smDb:  Result := skDb;
    smDir: Result := skDir;
  else
    if ByteSize <= InlineThreshold then
      Result := skDb
    else
      Result := skDir;
  end;
end;

function BuildThumbRelPath(
  const Sha256: string;
  MaxSize: Cardinal;
  Fmt: TThumbFormat
): string;
begin
  Assert(Length(Sha256) >= 4, 'sha256 must be at least 4 characters');
  Result := Format(
    '%d/%s/%s/%s/%s.%s',
    [
      MaxSize,
      ThumbFormatName(Fmt),
      Copy(Sha256, 1, 2),
      Copy(Sha256, 3, 2),
      Sha256,
      FormatExtension(Fmt)
    ]
  );
end;

function ResolveExternalPath(const DataDir, RelPath: string): string;
begin
  if DataDir = '' then
    Exit(RelPath);
  if DataDir[Length(DataDir)] = '/' then
    Result := DataDir + RelPath
  else
    Result := DataDir + '/' + RelPath;
end;

procedure WriteFileAtomic(const DestPath: string; const Data: TBytes);
var
  Parent, TmpPath: string;
  Fs: TFileStream;
begin
  Parent := ExtractFileDir(DestPath);
  if (Parent <> '') and (not DirectoryExists(Parent)) then
    ForceDirectories(Parent);

  TmpPath := Format(
    '%s.tmp.%d.%d',
    [DestPath, CurrentProcessId, PtrUInt(GetCurrentThreadId)]
  );
  try
    Fs := TFileStream.Create(TmpPath, fmCreate);
    try
      if Length(Data) > 0 then
        Fs.WriteBuffer(Data[0], Length(Data));
    finally
      Fs.Free;
    end;
    if not RenameFile(TmpPath, DestPath) then
      raise Exception.CreateFmt(
        'Failed to rename %s to %s', [TmpPath, DestPath]
      );
  except
    if FileExists(TmpPath) then
      DeleteFile(TmpPath);
    raise;
  end;
end;

function RemoveExternalFile(const FullPath: string): Boolean;
begin
  if not FileExists(FullPath) then
    Exit(False);
  Result := DeleteFile(FullPath);
end;

function SafeFileSize(const Path: string): QWord;
var
  St: Stat;
begin
  FillChar(St, SizeOf(St), 0);
  if fpLStat(PAnsiChar(Path), St) = 0 then
    Result := QWord(St.st_size)
  else
    Result := 0;
end;

function IsDirEmpty(const DirPath: string): Boolean;
var
  Dir: PDir;
  Ent: PDirEnt;
  Name: string;
begin
  Dir := fpOpenDir(PAnsiChar(DirPath));
  if Dir = nil then
    Exit(False);
  try
    while True do
    begin
      Ent := fpReadDir(Dir^);
      if Ent = nil then
        Break;
      Name := string(PAnsiChar(@Ent^.d_name[0]));
      if (Name <> '.') and (Name <> '..') then
        Exit(False);
    end;
    Result := True;
  finally
    fpCloseDir(Dir^);
  end;
end;

function NormalizeDir(const P: string): string;
begin
  Result := ExcludeTrailingPathDelimiter(ExpandFileName(P));
end;

function PruneEmptyParentDirs(const StartDir, StopAtDir: string): SizeUInt;
var
  NormStop, Current, Next: string;
begin
  Result := 0;
  NormStop := NormalizeDir(StopAtDir);
  Current := NormalizeDir(StartDir);

  while (Length(Current) > Length(NormStop)) and (Current <> NormStop) do
  begin
    if (not DirectoryExists(Current)) or (not IsDirEmpty(Current)) then
      Break;
    if not RemoveDir(Current) then
      Break;
    Inc(Result);
    Next := NormalizeDir(ExtractFileDir(Current));
    if Next = Current then
      Break;
    Current := Next;
  end;
end;

function RemoveExternalRelPaths(
  const DataDir: string;
  const RelPaths: TStringArray
): TExternalRemoveSummary;
var
  I: SizeInt;
  Full: string;
begin
  Result := Default(TExternalRemoveSummary);
  for I := 0 to High(RelPaths) do
  begin
    Full := ResolveExternalPath(DataDir, RelPaths[I]);
    if not FileExists(Full) then
    begin
      Inc(Result.MissingFiles);
      Continue;
    end;
    Inc(Result.FreedBytes, SafeFileSize(Full));
    if RemoveExternalFile(Full) then
    begin
      Inc(Result.RemovedFiles);
      Inc(Result.RemovedDirs, PruneEmptyParentDirs(ExtractFileDir(Full), DataDir));
    end;
  end;
end;

end.
