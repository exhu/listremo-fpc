unit lr_model;

{$mode objfpc}{$H+}
{$modeswitch advancedrecords}

interface

uses
  SysUtils;

const
  EmptyHash = '0';

type
  TStringArray = SysUtils.TStringArray;

  TEntryType = (etAll, etFile, etDir);
  TSortField = (sfPath, sfSize, sfMtime);

  TRoot = record
    Id: Int64;
    Name: string;
    Path: string;
    CreatedAt: Int64;
    LastSync: Int64;
    FreeSpace: QWord;
    HasLastSync: Boolean;
    HasFreeSpace: Boolean;
  end;
  TRootArray = array of TRoot;

  TRootSummary = record
    Root: TRoot;
    FileCount: QWord;
    DirCount: QWord;
    TotalSize: QWord;
  end;
  TRootSummaryArray = array of TRootSummary;

  TEntry = record
    Id: Int64;
    RootId: Int64;
    RootName: string;
    RelPath: string;
    ParentPath: string;
    Name: string;
    IsDir: Boolean;
    Size: QWord;
    Mtime: Int64;
    Sha256: string;
    function FullPath: string;
  end;
  TEntryArray = array of TEntry;

  TEntryStats = record
    FileCount: SizeUInt;
    DirCount: SizeUInt;
    TotalSize: QWord;
  end;

  TDuplicateGroup = record
    Sha256: string;
    Size: QWord;
    IsDir: Boolean;
    Entries: TEntryArray;
  end;
  TDuplicateGroupArray = array of TDuplicateGroup;

  TDuplicateStats = record
    GroupCount: SizeUInt;
    DuplicateCopies: SizeUInt;
    DuplicateBytes: QWord;
  end;

  TTargetSpec = record
    RootName: string;
    Subpath: string;
    HasSubpath: Boolean;
    class function Parse(
      const Spec: string;
      UseGlob: Boolean = False
    ): TTargetSpec; static;
  end;
  TTargetSpecArray = array of TTargetSpec;

function CheckRootNameError(const Name: string): string;
function CheckRootPathError(const Path: string): string;
procedure DeriveEntryPath(
  const RelPath: string;
  out ParentPath, Name: string
);
function CountEntries(const Entries: TEntryArray): TEntryStats;
function SummarizeDuplicates(
  const Groups: TDuplicateGroupArray
): TDuplicateStats;
function GroupDuplicates(const Entries: TEntryArray): TDuplicateGroupArray;
function ParseEntryType(const Raw: string; out Val: TEntryType): Boolean;
function ParseSortField(const Raw: string; out Val: TSortField): Boolean;

implementation

function TEntry.FullPath: string;
begin
  if RootName = '' then
  begin
    if RelPath = '.' then
      Exit('/')
    else
      Exit(RelPath);
  end;
  if (RelPath = '.') or (RelPath = '') then
    Exit(RootName + ':/');
  Result := RootName + ':/' + RelPath;
end;

class function TTargetSpec.Parse(
  const Spec: string;
  UseGlob: Boolean
): TTargetSpec;
var
  Trimmed, RName, Sub: string;
  ColonIdx: SizeInt;
begin
  Result.RootName := '';
  Result.Subpath := '';
  Result.HasSubpath := False;

  Trimmed := Trim(Spec);
  if Trimmed = '' then
  begin
    if UseGlob then
      Result.RootName := '*'
    else
      Result.RootName := '%';
    Exit;
  end;

  ColonIdx := Pos(':', Trimmed);
  if ColonIdx = 0 then
  begin
    Result.RootName := Trimmed;
    Exit;
  end;

  RName := Trim(Copy(Trimmed, 1, ColonIdx - 1));
  if RName <> '' then
    Result.RootName := RName
  else if UseGlob then
    Result.RootName := '*'
  else
    Result.RootName := '%';

  Sub := Copy(Trimmed, ColonIdx + 1, MaxInt);
  while (Length(Sub) > 0) and (Sub[1] = '/') do
    Delete(Sub, 1, 1);
  while (Length(Sub) > 0) and (Sub[Length(Sub)] = '/') do
    Delete(Sub, Length(Sub), 1);

  if (Sub = '') or (Sub = '.') then
  begin
    Result.Subpath := '';
    Result.HasSubpath := False;
  end
  else
  begin
    Result.Subpath := Sub;
    Result.HasSubpath := True;
  end;
end;

function CheckRootNameError(const Name: string): string;
var
  I: SizeInt;
begin
  if Name = '' then
    Exit('Root name cannot be empty.');
  for I := 1 to Length(Name) do
    if Name[I] = ':' then
      Exit('Root name cannot contain '':''.');
  Result := '';
end;

function CheckRootPathError(const Path: string): string;
begin
  if Path = '' then
    Result := 'Root path cannot be empty.'
  else
    Result := '';
end;

procedure DeriveEntryPath(
  const RelPath: string;
  out ParentPath, Name: string
);
var
  I: SizeInt;
begin
  if (RelPath = '.') or (RelPath = '') then
  begin
    Name := '.';
    ParentPath := '';
    Exit;
  end;
  for I := Length(RelPath) downto 1 do
  begin
    if RelPath[I] = '/' then
    begin
      Name := Copy(RelPath, I + 1, MaxInt);
      ParentPath := Copy(RelPath, 1, I - 1);
      Exit;
    end;
  end;
  Name := RelPath;
  ParentPath := '.';
end;

function CountEntries(const Entries: TEntryArray): TEntryStats;
var
  I: SizeInt;
begin
  Result.FileCount := 0;
  Result.DirCount := 0;
  Result.TotalSize := 0;
  for I := 0 to High(Entries) do
  begin
    if Entries[I].IsDir then
      Inc(Result.DirCount)
    else
    begin
      Inc(Result.FileCount);
      Inc(Result.TotalSize, Entries[I].Size);
    end;
  end;
end;

function SummarizeDuplicates(
  const Groups: TDuplicateGroupArray
): TDuplicateStats;
var
  I: SizeInt;
  Copies: SizeUInt;
begin
  Result.GroupCount := Length(Groups);
  Result.DuplicateCopies := 0;
  Result.DuplicateBytes := 0;
  for I := 0 to High(Groups) do
  begin
    Copies := Length(Groups[I].Entries);
    if Copies > 1 then
    begin
      Inc(Result.DuplicateCopies, Copies - 1);
      Inc(Result.DuplicateBytes, QWord(Copies - 1) * Groups[I].Size);
    end;
  end;
end;

function GroupDuplicates(const Entries: TEntryArray): TDuplicateGroupArray;
var
  I, StartIdx, Len, GroupCount, GIdx: SizeInt;
begin
  Result := nil;
  Len := Length(Entries);
  if Len = 0 then
    Exit;

  GroupCount := 0;
  I := 0;
  while I < Len do
  begin
    StartIdx := I;
    Inc(I);
    while (I < Len) and
          (Entries[I].IsDir = Entries[StartIdx].IsDir) and
          (Entries[I].Size = Entries[StartIdx].Size) and
          (Entries[I].Sha256 = Entries[StartIdx].Sha256) do
      Inc(I);
    Inc(GroupCount);
  end;

  SetLength(Result, GroupCount);
  GIdx := 0;
  I := 0;
  while I < Len do
  begin
    StartIdx := I;
    Inc(I);
    while (I < Len) and
          (Entries[I].IsDir = Entries[StartIdx].IsDir) and
          (Entries[I].Size = Entries[StartIdx].Size) and
          (Entries[I].Sha256 = Entries[StartIdx].Sha256) do
      Inc(I);
    Result[GIdx].Sha256 := Entries[StartIdx].Sha256;
    Result[GIdx].Size := Entries[StartIdx].Size;
    Result[GIdx].IsDir := Entries[StartIdx].IsDir;
    Result[GIdx].Entries := Copy(Entries, StartIdx, I - StartIdx);
    Inc(GIdx);
  end;
end;

function ParseEntryType(const Raw: string; out Val: TEntryType): Boolean;
begin
  if Raw = 'all' then
  begin
    Val := etAll;
    Exit(True);
  end;
  if Raw = 'file' then
  begin
    Val := etFile;
    Exit(True);
  end;
  if Raw = 'dir' then
  begin
    Val := etDir;
    Exit(True);
  end;
  Result := False;
end;

function ParseSortField(const Raw: string; out Val: TSortField): Boolean;
begin
  if Raw = 'path' then
  begin
    Val := sfPath;
    Exit(True);
  end;
  if Raw = 'size' then
  begin
    Val := sfSize;
    Exit(True);
  end;
  if Raw = 'mtime' then
  begin
    Val := sfMtime;
    Exit(True);
  end;
  Result := False;
end;

end.
