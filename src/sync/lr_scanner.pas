unit lr_scanner;

{$mode objfpc}{$H+}
{$modeswitch advancedrecords}
{$modeswitch nestedprocvars}

interface

uses
  SysUtils, lr_model, lr_sqlite, lr_progress;

type
  TSyncResult = record
    FileCount: QWord;
    DirCount: QWord;
    TotalSize: QWord;
    ReusedHashes: QWord;
    AddedPaths: TStringArray;
    ModifiedPaths: TStringArray;
    MetadataPaths: TStringArray;
    HashMismatchPaths: TStringArray;
    RemovedPaths: TStringArray;
    SyncedPaths: TStringArray;
    IgnoredPaths: TStringArray;
    Errors: TSyncIssueArray;
  end;

  TSyncOptions = record
    Force: Boolean;
    ForceHash: Boolean;
    DryRun: Boolean;
    BatchSize: SizeUInt;
    OnProgress: TSyncProgressCallback;
    OnIssue: TSyncIssueCallback;
  end;

function DefaultSyncOptions: TSyncOptions;
function IsDiskDirEmpty(const Path: string): Boolean;
function SyncRoot(
  Db: TSqliteDatabase;
  const Root: TRoot;
  const Options: TSyncOptions
): TSyncResult;

implementation

uses
  BaseUnix, Classes, lr_os, lr_pattern, lr_db_repo, lr_hasher;

type
  TScanDirResult = record
    Success: Boolean;
    Rec: TChildRecord;
  end;

function DefaultSyncOptions: TSyncOptions;
begin
  Result := Default(TSyncOptions);
  Result.BatchSize := 1000;
end;

function IsDiskDirEmpty(const Path: string): Boolean;
var
  Dir: PDir;
  Ent: PDirEnt;
  Name: string;
begin
  Dir := fpOpenDir(PAnsiChar(Path));
  if Dir = nil then
    Exit(True);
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

procedure AppendStr(var Arr: TStringArray; var Cnt: SizeInt; const S: string);
begin
  if Cnt >= Length(Arr) then
  begin
    if Length(Arr) = 0 then
      SetLength(Arr, 16)
    else
      SetLength(Arr, Length(Arr) * 2);
  end;
  Arr[Cnt] := S;
  Inc(Cnt);
end;

function CompareUtf8ByteOrder(List: TStringList; Index1, Index2: Integer): Integer;
begin
  Result := CompareStr(List[Index1], List[Index2]);
end;

procedure SortStringArray(var Arr: TStringArray);
var
  SL: TStringList;
  I: SizeInt;
begin
  if Length(Arr) <= 1 then
    Exit;
  SL := TStringList.Create;
  try
    SL.Capacity := Length(Arr);
    for I := 0 to High(Arr) do
      SL.Add(Arr[I]);
    SL.CustomSort(@CompareUtf8ByteOrder);
    for I := 0 to High(Arr) do
      Arr[I] := SL[I];
  finally
    SL.Free;
  end;
end;

function ReadDirMtime(const Path: string): Int64;
var
  St: Stat;
begin
  FillChar(St, SizeOf(St), 0);
  if fpLStat(PAnsiChar(Path), St) = 0 then
    Result := St.st_mtime
  else
    Result := 0;
end;

function JoinDiskPath(const Base, Child: string): string;
begin
  if (Length(Base) > 0) and (Base[Length(Base)] = '/') then
    Result := Base + Child
  else
    Result := Base + '/' + Child;
end;

function JoinRelPath(const ParentRel, Child: string): string;
begin
  if ParentRel = '.' then
    Result := Child
  else
    Result := ParentRel + '/' + Child;
end;

function SumDirChildren(const Children: TChildRecordArray): TDirectoryHashResult;
var
  I: SizeInt;
begin
  Result.Sha256 := EmptyHash;
  Result.TotalSize := 0;
  for I := 0 to High(Children) do
    Inc(Result.TotalSize, Children[I].Size);
end;

type
  TScannerState = class
  public
    RootId: Int64;
    RootName: string;
    ForceHash: Boolean;
    DryRun: Boolean;
    BatchSize: SizeUInt;
    CachedMap: TCachedFileMap;
    CachedDirMtimes: TDirMtimeMap;
    IgnorePatterns: TStringArray;
    OnProgress: TSyncProgressCallback;
    OnIssue: TSyncIssueCallback;
    EntryRepo: TEntryRepository;
    FileHasher: TFileHasher;
    PendingBatch: TEntryArray;
    PendingCount: SizeInt;
    Stats: TSyncResult;
    AddedCnt, ModCnt, MetaCnt, MismatchCnt, RemovedCnt, SyncedCnt,
      IgnoredCnt, ErrCnt: SizeInt;

    function MakeProgress(
      Phase: TSyncPhase;
      const CurrentPath: string
    ): TSyncProgress;
    procedure AppendEntry(const E: TEntry);
    procedure FlushBatch;
    procedure RecordIssue(const Path, Msg: string; IsDir: Boolean);
    function ComputeFileHash(
      const DiskPath, ChildRelPath: string;
      Size: QWord
    ): string;
    function ResolveFileHash(
      const DiskPath, ChildRelPath: string;
      Size: QWord;
      Mtime: Int64
    ): string;
    function ScanFile(
      const DiskPath, ParentRel, ChildRel, ChildName: string;
      Size: QWord;
      Mtime: Int64
    ): TChildRecord;
    function ScanDir(
      const DiskPath, RelPath: string;
      DirMtime: Int64
    ): TScanDirResult;
    procedure CollectRemovedPaths;
    procedure TrimResultArrays;
  end;

function TScannerState.MakeProgress(
  Phase: TSyncPhase;
  const CurrentPath: string
): TSyncProgress;
begin
  Result := Default(TSyncProgress);
  Result.Phase := Phase;
  Result.CurrentPath := CurrentPath;
  Result.FileCount := Stats.FileCount;
  Result.DirCount := Stats.DirCount;
  Result.TotalBytes := Stats.TotalSize;
end;

procedure TScannerState.AppendEntry(const E: TEntry);
begin
  if DryRun then
    Exit;
  if PendingCount >= Length(PendingBatch) then
  begin
    if Length(PendingBatch) = 0 then
      SetLength(PendingBatch, 1000)
    else
      SetLength(PendingBatch, Length(PendingBatch) * 2);
  end;
  PendingBatch[PendingCount] := E;
  Inc(PendingCount);
  if (BatchSize > 0) and (SizeUInt(PendingCount) >= BatchSize) then
    FlushBatch;
end;

procedure TScannerState.FlushBatch;
var
  Slice: TEntryArray;
begin
  if PendingCount = 0 then
    Exit;
  Slice := Copy(PendingBatch, 0, PendingCount);
  try
    EntryRepo.StageEntriesBatch(RootId, Slice);
    PendingCount := 0;
  except
    on E: Exception do
    begin
      RecordIssue(RootName, 'Batch staging failed: ' + E.Message, True);
      raise;
    end;
  end;
end;

procedure TScannerState.RecordIssue(
  const Path, Msg: string;
  IsDir: Boolean
);
var
  Issue: TSyncIssue;
begin
  Issue.Path := Path;
  Issue.Message := Msg;
  Issue.IsDir := IsDir;
  if ErrCnt >= Length(Stats.Errors) then
  begin
    if Length(Stats.Errors) = 0 then
      SetLength(Stats.Errors, 16)
    else
      SetLength(Stats.Errors, Length(Stats.Errors) * 2);
  end;
  Stats.Errors[ErrCnt] := Issue;
  Inc(ErrCnt);
  if Assigned(OnIssue) then
    OnIssue(Issue);
end;

function TScannerState.ComputeFileHash(
  const DiskPath, ChildRelPath: string;
  Size: QWord
): string;
  procedure OnChunk(BytesHashed, TotalBytes: QWord);
  var
    P: TSyncProgress;
  begin
    P := MakeProgress(spHashing, ChildRelPath);
    P.TotalBytes := Stats.TotalSize + BytesHashed;
    P.FileBytesHashed := BytesHashed;
    P.FileBytesTotal := TotalBytes;
    OnProgress(P);
  end;
begin
  if not Assigned(OnProgress) then
    Exit(FileHasher.HashFile(DiskPath, Size, nil));
  OnChunk(0, Size);
  Result := FileHasher.HashFile(DiskPath, Size, @OnChunk);
end;

function TScannerState.ResolveFileHash(
  const DiskPath, ChildRelPath: string;
  Size: QWord;
  Mtime: Int64
): string;
var
  Cached: TCachedFileEntry;
  HasCached, MetaMatch: Boolean;
  NewHash: string;
begin
  Cached := Default(TCachedFileEntry);
  HasCached := CachedMap.TryGetValue(ChildRelPath, Cached);
  MetaMatch := HasCached and (Cached.Size = Size) and (Cached.Mtime = Mtime);

  if (not ForceHash) and MetaMatch then
  begin
    Inc(Stats.ReusedHashes);
    Exit(Cached.Sha256);
  end;

  if DryRun then
  begin
    AppendStr(Stats.SyncedPaths, SyncedCnt, ChildRelPath);
    if not HasCached then
      AppendStr(Stats.AddedPaths, AddedCnt, ChildRelPath)
    else if not MetaMatch then
      AppendStr(Stats.ModifiedPaths, ModCnt, ChildRelPath);
    Exit(EmptyHash);
  end;

  NewHash := ComputeFileHash(DiskPath, ChildRelPath, Size);
  if not HasCached then
    AppendStr(Stats.AddedPaths, AddedCnt, ChildRelPath)
  else if NewHash <> Cached.Sha256 then
  begin
    if MetaMatch then
      AppendStr(Stats.HashMismatchPaths, MismatchCnt, ChildRelPath)
    else
      AppendStr(Stats.ModifiedPaths, ModCnt, ChildRelPath);
  end
  else if not MetaMatch then
    AppendStr(Stats.MetadataPaths, MetaCnt, ChildRelPath);

  Result := NewHash;
end;

function TScannerState.ScanFile(
  const DiskPath, ParentRel, ChildRel, ChildName: string;
  Size: QWord;
  Mtime: Int64
): TChildRecord;
var
  P: TSyncProgress;
  FileHash: string;
  FileEntry: TEntry;
begin
  if Assigned(OnProgress) then
  begin
    P := MakeProgress(spScanning, ChildRel);
    P.FileBytesTotal := Size;
    OnProgress(P);
  end;

  FileHash := ResolveFileHash(DiskPath, ChildRel, Size, Mtime);
  CachedMap.Remove(ChildRel);

  FileEntry := Default(TEntry);
  FileEntry.RootId := RootId;
  FileEntry.RootName := RootName;
  FileEntry.RelPath := ChildRel;
  FileEntry.ParentPath := ParentRel;
  FileEntry.Name := ChildName;
  FileEntry.IsDir := False;
  FileEntry.Size := Size;
  FileEntry.Mtime := Mtime;
  FileEntry.Sha256 := FileHash;

  Inc(Stats.FileCount);
  Inc(Stats.TotalSize, Size);
  AppendEntry(FileEntry);

  Result.Name := ChildName;
  Result.IsDir := False;
  Result.Sha256 := FileHash;
  Result.Size := Size;
end;

function TScannerState.ScanDir(
  const DiskPath, RelPath: string;
  DirMtime: Int64
): TScanDirResult;
var
  Dir: PDir;
  Ent: PDirEnt;
  ChildName, ChildDisk, ChildRel: string;
  St: Stat;
  IsDir, IsFile, IsLink: Boolean;
  Children: TChildRecordArray;
  ChildCount: SizeInt;
  SubRes: TScanDirResult;
  HashRes: TDirectoryHashResult;
  DirEntry: TEntry;
  CachedDirMtime: Int64;
  P: TSyncProgress;
begin
  Result := Default(TScanDirResult);
  if Assigned(OnProgress) then
  begin
    P := MakeProgress(spScanning, RelPath);
    OnProgress(P);
  end;

  Dir := fpOpenDir(PAnsiChar(DiskPath));
  if Dir = nil then
  begin
    if RelPath = '.' then
      raise Exception.CreateFmt(
        'Cannot open directory: %s (errno %d)', [DiskPath, fpgeterrno]
      );
    RecordIssue(
      DiskPath,
      Format('Cannot open directory (errno %d)', [fpgeterrno]),
      True
    );
    Exit;
  end;

  Children := nil;
  ChildCount := 0;
  try
    while True do
    begin
      Ent := fpReadDir(Dir^);
      if Ent = nil then
        Break;
      ChildName := string(PAnsiChar(@Ent^.d_name[0]));
      if (ChildName = '.') or (ChildName = '..') then
        Continue;

      ChildDisk := JoinDiskPath(DiskPath, ChildName);
      FillChar(St, SizeOf(St), 0);
      if fpLStat(PAnsiChar(ChildDisk), St) <> 0 then
      begin
        RecordIssue(
          ChildDisk,
          Format('Cannot stat entry (errno %d)', [fpgeterrno]),
          False
        );
        Continue;
      end;

      IsLink := fpS_ISLNK(St.st_mode);
      if IsLink then
        Continue;

      IsDir := fpS_ISDIR(St.st_mode);
      IsFile := fpS_ISREG(St.st_mode);
      ChildRel := JoinRelPath(RelPath, ChildName);

      if MatchesIgnoreList(ChildRel, IsDir, IgnorePatterns) then
      begin
        if IsDir then
          AppendStr(Stats.IgnoredPaths, IgnoredCnt, ChildRel + '/')
        else
          AppendStr(Stats.IgnoredPaths, IgnoredCnt, ChildRel);
        Continue;
      end;

      if IsFile then
      begin
        try
          if ChildCount >= Length(Children) then
          begin
            if Length(Children) = 0 then
              SetLength(Children, 16)
            else
              SetLength(Children, Length(Children) * 2);
          end;
          Children[ChildCount] := ScanFile(
            ChildDisk, RelPath, ChildRel, ChildName,
            QWord(St.st_size), St.st_mtime
          );
          Inc(ChildCount);
        except
          on E: Exception do
            RecordIssue(ChildDisk, E.Message, False);
        end;
      end
      else if IsDir then
      begin
        SubRes := ScanDir(ChildDisk, ChildRel, St.st_mtime);
        if SubRes.Success then
        begin
          if ChildCount >= Length(Children) then
          begin
            if Length(Children) = 0 then
              SetLength(Children, 16)
            else
              SetLength(Children, Length(Children) * 2);
          end;
          Children[ChildCount] := SubRes.Rec;
          Inc(ChildCount);
        end;
      end;
    end;
  finally
    fpCloseDir(Dir^);
  end;

  SetLength(Children, ChildCount);
  if DryRun then
    HashRes := SumDirChildren(Children)
  else
    HashRes := HashDirectory(Children);

  DirEntry := Default(TEntry);
  DirEntry.RootId := RootId;
  DirEntry.RootName := RootName;
  DirEntry.RelPath := RelPath;
  DeriveEntryPath(RelPath, DirEntry.ParentPath, DirEntry.Name);
  DirEntry.IsDir := True;
  DirEntry.Size := HashRes.TotalSize;
  DirEntry.Mtime := DirMtime;
  DirEntry.Sha256 := HashRes.Sha256;

  if RelPath <> '.' then
  begin
    Inc(Stats.DirCount);
    if DryRun then
    begin
      if ForceHash or (CachedDirMtimes = nil) or
         (not CachedDirMtimes.TryGetValue(RelPath, CachedDirMtime)) or
         (CachedDirMtime <> DirMtime) then
        AppendStr(Stats.SyncedPaths, SyncedCnt, RelPath + '/');
    end;
  end;

  AppendEntry(DirEntry);
  Result.Success := True;
  Result.Rec.Name := DirEntry.Name;
  Result.Rec.IsDir := True;
  Result.Rec.Sha256 := HashRes.Sha256;
  Result.Rec.Size := HashRes.TotalSize;
end;

procedure TScannerState.CollectRemovedPaths;
var
  Key: string;
begin
  if CachedMap.Count = 0 then
    Exit;
  for Key in CachedMap.Keys do
    AppendStr(Stats.RemovedPaths, RemovedCnt, Key);
end;

procedure TScannerState.TrimResultArrays;
begin
  SetLength(Stats.AddedPaths, AddedCnt);
  SetLength(Stats.ModifiedPaths, ModCnt);
  SetLength(Stats.MetadataPaths, MetaCnt);
  SetLength(Stats.HashMismatchPaths, MismatchCnt);
  SetLength(Stats.RemovedPaths, RemovedCnt);
  SetLength(Stats.SyncedPaths, SyncedCnt);
  SetLength(Stats.IgnoredPaths, IgnoredCnt);
  SetLength(Stats.Errors, ErrCnt);

  SortStringArray(Stats.AddedPaths);
  SortStringArray(Stats.ModifiedPaths);
  SortStringArray(Stats.MetadataPaths);
  SortStringArray(Stats.HashMismatchPaths);
  SortStringArray(Stats.RemovedPaths);
  SortStringArray(Stats.SyncedPaths);
  SortStringArray(Stats.IgnoredPaths);
end;

function SyncRoot(
  Db: TSqliteDatabase;
  const Root: TRoot;
  const Options: TSyncOptions
): TSyncResult;
var
  EntryRepo: TEntryRepository;
  RootRepo: TRootRepository;
  State: TScannerState;
  SaveParams: TSyncSaveParams;
  FreeBytes: QWord;
  P: TSyncProgress;
begin
  if not DirectoryExists(Root.Path) then
    raise Exception.CreateFmt(
      'Root path does not exist or is not a directory: %s', [Root.Path]
    );

  EntryRepo := TEntryRepository.Create(Db);
  if (not Options.Force) and IsDiskDirEmpty(Root.Path) and
     EntryRepo.HasCatalogedEntries(Root.Id) then
    raise Exception.CreateFmt(
      'Fatal error: Root path ''%s'' is empty while database is not. ' +
      'Use --force to continue (and empty database root).',
      [Root.Path]
    );

  RootRepo := TRootRepository.Create(Db);
  State := TScannerState.Create;
  try
    State.RootId := Root.Id;
    State.RootName := Root.Name;
    State.ForceHash := Options.ForceHash;
    State.DryRun := Options.DryRun;
    State.BatchSize := Options.BatchSize;
    State.CachedMap := EntryRepo.GetFileEntriesMap(Root.Id);
    if Options.DryRun then
      State.CachedDirMtimes := EntryRepo.GetDirMtimesMap(Root.Id)
    else
      State.CachedDirMtimes := nil;
    State.IgnorePatterns := RootRepo.ListIgnorePatterns(Root.Id);
    State.OnProgress := Options.OnProgress;
    State.OnIssue := Options.OnIssue;
    State.EntryRepo := EntryRepo;
    State.FileHasher := TFileHasher.Create(DefaultHashChunkSize);

    try
      State.ScanDir(Root.Path, '.', ReadDirMtime(Root.Path));
      State.CollectRemovedPaths;
      if not Options.DryRun then
      begin
        State.FlushBatch;
        if Assigned(Options.OnProgress) then
        begin
          P := State.MakeProgress(spSaving, '');
          Options.OnProgress(P);
        end;
        SaveParams := Default(TSyncSaveParams);
        SaveParams.RootId := Root.Id;
        SaveParams.Timestamp := UtcUnixNow;
        SaveParams.HasFreeSpace := GetDeviceFreeSpace(Root.Path, FreeBytes);
        if SaveParams.HasFreeSpace then
          SaveParams.FreeSpace := FreeBytes;
        State.EntryRepo.CommitStagedSync(SaveParams);
      end;
      State.TrimResultArrays;
      Result := State.Stats;
    except
      if not Options.DryRun then
        try
          State.EntryRepo.ClearStagedEntries(Root.Id);
        except
          // Ignore cleanup failure
        end;
      raise;
    end;
  finally
    State.CachedDirMtimes.Free;
    State.CachedMap.Free;
    State.Free;
  end;
end;

end.
