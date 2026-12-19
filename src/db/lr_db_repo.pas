unit lr_db_repo;

{$mode objfpc}{$H+}
{$modeswitch advancedrecords}
{$modeswitch nestedprocvars}

interface

uses
  SysUtils, ctypes, Generics.Collections,
  lr_model, lr_pattern, lr_sqlite;

type
  TCachedFileEntry = record
    Size: QWord;
    Mtime: Int64;
    Sha256: string;
  end;

  TCachedFileMap = specialize TDictionary<string, TCachedFileEntry>;
  TDirMtimeMap = specialize TDictionary<string, Int64>;

  TSyncSaveParams = record
    RootId: Int64;
    Timestamp: Int64;
    FreeSpace: QWord;
    HasFreeSpace: Boolean;
  end;

  TListEntriesFilter = record
    Subpath: string;
    TypeFilter: TEntryType;
    SortField: TSortField;
    UseGlob: Boolean;
    HashPattern: string;
  end;

  THashQueryFilter = record
    Targets: TTargetSpecArray;
    TypeFilter: TEntryType;
    SkipEmpty: Boolean;
    UseGlob: Boolean;
  end;

  TEntryBatchCallback = procedure(const Batch: TEntryArray) is nested;

  TRootRepository = record
  private
    FDb: TSqliteDatabase;
    FFreeSpaceCache: ShortInt;
    FIgnoresTableCache: ShortInt;
    function HasFreeSpaceColumn: Boolean;
    function HasRootIgnoresTable: Boolean;
    function ReadRootRow(Stmt: TSqliteStatement): TRoot;
    function SelectRoots(
      const WhereClause: string;
      const BindText1: string = '';
      HasBindText: Boolean = False;
      BindId: Int64 = 0;
      HasBindId: Boolean = False
    ): TRootArray;
  public
    class function Create(Db: TSqliteDatabase): TRootRepository; static;
    function AddRoot(const Name, Path: string): Int64;
    function InsertImportedRoot(const SrcRoot: TRoot): Int64;
    procedure UpdateImportedRoot(TargetRootId: Int64; const SrcRoot: TRoot);
    function RemoveRoot(const Name: string): Boolean;
    function SetPath(const Name, NewPath: string): Boolean;
    function FindByName(const Name: string; out Root: TRoot): Boolean;
    function FindById(Id: Int64; out Root: TRoot): Boolean;
    function FindByNamePattern(const Pat: TNamePattern): TRootArray;
    function ListRoots: TRootArray;
    function ListRootSummaries(
      const Pattern: string = '';
      UseGlob: Boolean = False
    ): TRootSummaryArray;
    procedure UpdateLastSync(const Params: TSyncSaveParams);
    function ListIgnorePatterns(RootId: Int64): TStringArray;
    function AddIgnorePatterns(
      RootId: Int64;
      const Patterns: TStringArray
    ): TStringArray;
    function ClearIgnorePatterns(RootId: Int64): TStringArray;
  end;

  TEntryRepository = record
  private
    FDb: TSqliteDatabase;
    FStagingReady: Boolean;
    procedure EnsureStagingTable;
    procedure BindAndExecuteBatch(
      Stmt: TSqliteStatement;
      RootId: Int64;
      const Batch: TEntryArray
    );
    procedure DeleteUnstagedEntries(RootId: Int64);
    procedure UpsertFromStaging(RootId: Int64);
    function ReadEntries(Stmt: TSqliteStatement): TEntryArray;
    function QueryGroupedEntries(
      const Filter: THashQueryFilter;
      const HavingClause: string
    ): TEntryArray;
  public
    class function Create(Db: TSqliteDatabase): TEntryRepository; static;
    function GetFileEntriesMap(RootId: Int64): TCachedFileMap;
    function GetDirMtimesMap(RootId: Int64): TDirMtimeMap;
    function HasCatalogedEntries(RootId: Int64): Boolean;
    procedure ClearRootEntries(RootId: Int64);
    procedure UpsertEntriesBatch(RootId: Int64; const Batch: TEntryArray);
    procedure StageEntriesBatch(RootId: Int64; const Batch: TEntryArray);
    procedure ClearStagedEntries(RootId: Int64);
    procedure CommitStagedSync(const Params: TSyncSaveParams);
    procedure SaveSyncEntries(
      const Params: TSyncSaveParams;
      const AllEntries: TEntryArray
    );
    procedure ForEachEntryBatchByRootId(
      RootId: Int64;
      BatchSize: SizeUInt;
      OnBatch: TEntryBatchCallback
    );
    function ListEntriesByRootId(
      RootId: Int64;
      const Filter: TListEntriesFilter
    ): TEntryArray;
    function ListEntriesByPattern(
      const RootPattern: string;
      const Filter: TListEntriesFilter
    ): TEntryArray;
    function ListDuplicates(const Filter: THashQueryFilter): TEntryArray;
    function ListUnique(const Filter: THashQueryFilter): TEntryArray;
  end;

implementation

uses
  lr_os, lr_db_schema, lr_db_sql;

procedure ValidateRootFields(const Name, Path: string);
var
  Err: string;
begin
  Err := CheckRootNameError(Name);
  if Err <> '' then
    raise Exception.Create(Err);
  Err := CheckRootPathError(Path);
  if Err <> '' then
    raise Exception.Create(Err);
end;

class function TRootRepository.Create(Db: TSqliteDatabase): TRootRepository;
begin
  Result.FDb := Db;
  Result.FFreeSpaceCache := -1;
  Result.FIgnoresTableCache := -1;
end;

function TRootRepository.HasFreeSpaceColumn: Boolean;
begin
  if FFreeSpaceCache < 0 then
  begin
    if ColumnExists(FDb, 'roots', 'free_space') then
      FFreeSpaceCache := 1
    else
      FFreeSpaceCache := 0;
  end;
  Result := FFreeSpaceCache = 1;
end;

function TRootRepository.HasRootIgnoresTable: Boolean;
begin
  if FIgnoresTableCache < 0 then
  begin
    if TableExists(FDb, 'root_ignores') then
      FIgnoresTableCache := 1
    else
      FIgnoresTableCache := 0;
  end;
  Result := FIgnoresTableCache = 1;
end;

function TRootRepository.ReadRootRow(Stmt: TSqliteStatement): TRoot;
begin
  Result := Default(TRoot);
  Result.Id := Stmt.ColumnInt64(0);
  Result.Name := Stmt.ColumnText(1);
  Result.Path := Stmt.ColumnText(2);
  Result.CreatedAt := Stmt.ColumnInt64(3);
  if not Stmt.ColumnIsNull(4) then
  begin
    Result.LastSync := Stmt.ColumnInt64(4);
    Result.HasLastSync := True;
  end;
  if not Stmt.ColumnIsNull(5) then
  begin
    Result.FreeSpace := QWord(Stmt.ColumnInt64(5));
    Result.HasFreeSpace := True;
  end;
end;

function TRootRepository.SelectRoots(
  const WhereClause: string;
  const BindText1: string;
  HasBindText: Boolean;
  BindId: Int64;
  HasBindId: Boolean
): TRootArray;
var
  FreeCol: string;
  Stmt: TSqliteStatement;
  Count, Cap: SizeInt;
begin
  Result := nil;
  if HasFreeSpaceColumn then
    FreeCol := 'free_space'
  else
    FreeCol := 'NULL AS free_space';

  Stmt := FDb.Prepare(Format(
    'SELECT id, name, path, created_at, last_sync, %s FROM roots %s;',
    [FreeCol, WhereClause]
  ));
  try
    if HasBindText then
      Stmt.BindText(1, BindText1)
    else if HasBindId then
      Stmt.BindInt64(1, BindId);

    Count := 0;
    Cap := 16;
    SetLength(Result, Cap);
    while Stmt.Step do
    begin
      if Count >= Cap then
      begin
        Cap := Cap * 2;
        SetLength(Result, Cap);
      end;
      Result[Count] := ReadRootRow(Stmt);
      Inc(Count);
    end;
    SetLength(Result, Count);
  finally
    Stmt.Free;
  end;
end;

function TRootRepository.AddRoot(const Name, Path: string): Int64;
var
  Stmt: TSqliteStatement;
begin
  ValidateRootFields(Name, Path);
  Stmt := FDb.Prepare(
    'INSERT INTO roots (name, path, created_at) VALUES (?, ?, ?);'
  );
  try
    Stmt.BindText(1, Name);
    Stmt.BindText(2, Path);
    Stmt.BindInt64(3, UtcUnixNow);
    Stmt.Exec;
    Result := FDb.LastInsertRowId;
  finally
    Stmt.Free;
  end;
end;

function TRootRepository.InsertImportedRoot(const SrcRoot: TRoot): Int64;
var
  Stmt: TSqliteStatement;
begin
  ValidateRootFields(SrcRoot.Name, SrcRoot.Path);
  Stmt := FDb.Prepare(
    'INSERT INTO roots (name, path, created_at, last_sync, free_space) ' +
    'VALUES (?, ?, ?, ?, ?);'
  );
  try
    Stmt.BindText(1, SrcRoot.Name);
    Stmt.BindText(2, SrcRoot.Path);
    Stmt.BindInt64(3, SrcRoot.CreatedAt);
    if SrcRoot.HasLastSync then
      Stmt.BindInt64(4, SrcRoot.LastSync)
    else
      Stmt.BindNull(4);
    if SrcRoot.HasFreeSpace then
      Stmt.BindInt64(5, Int64(SrcRoot.FreeSpace))
    else
      Stmt.BindNull(5);
    Stmt.Exec;
    Result := FDb.LastInsertRowId;
  finally
    Stmt.Free;
  end;
end;

procedure TRootRepository.UpdateImportedRoot(
  TargetRootId: Int64;
  const SrcRoot: TRoot
);
var
  Err: string;
  Stmt: TSqliteStatement;
begin
  Err := CheckRootPathError(SrcRoot.Path);
  if Err <> '' then
    raise Exception.Create(Err);
  Stmt := FDb.Prepare(
    'UPDATE roots SET path = ?, last_sync = ?, free_space = ? WHERE id = ?;'
  );
  try
    Stmt.BindText(1, SrcRoot.Path);
    if SrcRoot.HasLastSync then
      Stmt.BindInt64(2, SrcRoot.LastSync)
    else
      Stmt.BindNull(2);
    if SrcRoot.HasFreeSpace then
      Stmt.BindInt64(3, Int64(SrcRoot.FreeSpace))
    else
      Stmt.BindNull(3);
    Stmt.BindInt64(4, TargetRootId);
    Stmt.Exec;
  finally
    Stmt.Free;
  end;
end;

function TRootRepository.RemoveRoot(const Name: string): Boolean;
var
  Stmt: TSqliteStatement;
begin
  Stmt := FDb.Prepare('DELETE FROM roots WHERE name = ?;');
  try
    Stmt.BindText(1, Name);
    Stmt.Exec;
    Result := FDb.Changes > 0;
  finally
    Stmt.Free;
  end;
end;

function TRootRepository.SetPath(const Name, NewPath: string): Boolean;
var
  Stmt: TSqliteStatement;
begin
  ValidateRootFields(Name, NewPath);
  Stmt := FDb.Prepare('UPDATE roots SET path = ? WHERE name = ?;');
  try
    Stmt.BindText(1, NewPath);
    Stmt.BindText(2, Name);
    Stmt.Exec;
    Result := FDb.Changes > 0;
  finally
    Stmt.Free;
  end;
end;

function TRootRepository.FindByName(
  const Name: string;
  out Root: TRoot
): Boolean;
var
  Found: TRootArray;
begin
  Root := Default(TRoot);
  Found := SelectRoots('WHERE name = ?', Name, True);
  if Length(Found) = 0 then
    Exit(False);
  Root := Found[0];
  Result := True;
end;

function TRootRepository.FindById(Id: Int64; out Root: TRoot): Boolean;
var
  Found: TRootArray;
begin
  Root := Default(TRoot);
  Found := SelectRoots('WHERE id = ?', '', False, Id, True);
  if Length(Found) = 0 then
    Exit(False);
  Root := Found[0];
  Result := True;
end;

function TRootRepository.FindByNamePattern(
  const Pat: TNamePattern
): TRootArray;
var
  WhereSql: string;
begin
  WhereSql := 'WHERE ' + BuildPatternMatchSql('name', Pat.UseGlob) +
              ' ORDER BY name';
  Result := SelectRoots(WhereSql, Pat.ToSqlPattern, True);
end;

function TRootRepository.ListRoots: TRootArray;
begin
  Result := SelectRoots('ORDER BY name');
end;

function TRootRepository.ListRootSummaries(
  const Pattern: string;
  UseGlob: Boolean
): TRootSummaryArray;
var
  FreeCol, Sql: string;
  Pat: TNamePattern;
  Stmt: TSqliteStatement;
  Count, Cap: SizeInt;
  Idx: cint;
begin
  Result := nil;
  if HasFreeSpaceColumn then
    FreeCol := 'r.free_space'
  else
    FreeCol := 'NULL AS free_space';

  Sql :=
    'SELECT r.id, r.name, r.path, r.created_at, r.last_sync, ' + FreeCol + ', ' +
    '  COALESCE(SUM(CASE WHEN e.is_dir = 0 THEN 1 ELSE 0 END), 0) AS file_cnt, ' +
    '  COALESCE(SUM(CASE WHEN e.is_dir = 1 AND e.rel_path != ''.'' THEN 1 ELSE 0 END), 0) AS dir_cnt, ' +
    '  COALESCE(SUM(CASE WHEN e.is_dir = 0 THEN e.size ELSE 0 END), 0) AS total_sz ' +
    'FROM roots r ' +
    'LEFT JOIN entries e ON e.root_id = r.id ';

  if Pattern <> '' then
  begin
    Pat.Text := Pattern;
    Pat.UseGlob := UseGlob;
    Sql := Sql + 'WHERE ' + BuildPatternMatchSql('r.name', UseGlob) + ' ';
  end;
  Sql := Sql + 'GROUP BY r.id ORDER BY r.name ASC;';

  Stmt := FDb.Prepare(Sql);
  try
    if Pattern <> '' then
    begin
      Idx := 1;
      BindPatternMatch(Stmt, Idx, Pat);
    end;
    Count := 0;
    Cap := 16;
    SetLength(Result, Cap);
    while Stmt.Step do
    begin
      if Count >= Cap then
      begin
        Cap := Cap * 2;
        SetLength(Result, Cap);
      end;
      Result[Count].Root := ReadRootRow(Stmt);
      Result[Count].FileCount := QWord(Stmt.ColumnInt64(6));
      Result[Count].DirCount := QWord(Stmt.ColumnInt64(7));
      Result[Count].TotalSize := QWord(Stmt.ColumnInt64(8));
      Inc(Count);
    end;
    SetLength(Result, Count);
  finally
    Stmt.Free;
  end;
end;

procedure TRootRepository.UpdateLastSync(const Params: TSyncSaveParams);
var
  Stmt: TSqliteStatement;
begin
  if Params.HasFreeSpace and HasFreeSpaceColumn then
  begin
    Stmt := FDb.Prepare(
      'UPDATE roots SET last_sync = ?, free_space = ? WHERE id = ?;'
    );
    try
      Stmt.BindInt64(1, Params.Timestamp);
      Stmt.BindInt64(2, Int64(Params.FreeSpace));
      Stmt.BindInt64(3, Params.RootId);
      Stmt.Exec;
    finally
      Stmt.Free;
    end;
  end
  else
  begin
    Stmt := FDb.Prepare('UPDATE roots SET last_sync = ? WHERE id = ?;');
    try
      Stmt.BindInt64(1, Params.Timestamp);
      Stmt.BindInt64(2, Params.RootId);
      Stmt.Exec;
    finally
      Stmt.Free;
    end;
  end;
end;

function TRootRepository.ListIgnorePatterns(RootId: Int64): TStringArray;
var
  Stmt: TSqliteStatement;
  Count, Cap: SizeInt;
begin
  Result := nil;
  if not HasRootIgnoresTable then
    Exit;
  Stmt := FDb.Prepare(
    'SELECT pattern FROM root_ignores WHERE root_id = ? ORDER BY id ASC;'
  );
  try
    Stmt.BindInt64(1, RootId);
    Count := 0;
    Cap := 16;
    SetLength(Result, Cap);
    while Stmt.Step do
    begin
      if Count >= Cap then
      begin
        Cap := Cap * 2;
        SetLength(Result, Cap);
      end;
      Result[Count] := Stmt.ColumnText(0);
      Inc(Count);
    end;
    SetLength(Result, Count);
  finally
    Stmt.Free;
  end;
end;

function TRootRepository.AddIgnorePatterns(
  RootId: Int64;
  const Patterns: TStringArray
): TStringArray;
var
  Stmt: TSqliteStatement;
  I, Count: SizeInt;
begin
  Result := nil;
  if (Length(Patterns) = 0) or (not HasRootIgnoresTable) then
    Exit;
  SetLength(Result, Length(Patterns));
  Count := 0;
  FDb.BeginTransaction;
  try
    Stmt := FDb.Prepare(
      'INSERT OR IGNORE INTO root_ignores (root_id, pattern) VALUES (?, ?);'
    );
    try
      for I := 0 to High(Patterns) do
      begin
        if Patterns[I] = '' then
          Continue;
        Stmt.Reset;
        Stmt.BindInt64(1, RootId);
        Stmt.BindText(2, Patterns[I]);
        Stmt.Exec;
        if FDb.Changes > 0 then
        begin
          Result[Count] := Patterns[I];
          Inc(Count);
        end;
      end;
    finally
      Stmt.Free;
    end;
    FDb.CommitTransaction;
  except
    FDb.RollbackTransaction;
    raise;
  end;
  SetLength(Result, Count);
end;

function TRootRepository.ClearIgnorePatterns(RootId: Int64): TStringArray;
var
  Stmt: TSqliteStatement;
begin
  Result := nil;
  if not HasRootIgnoresTable then
    Exit;
  FDb.BeginTransaction;
  try
    Result := ListIgnorePatterns(RootId);
    if Length(Result) > 0 then
    begin
      Stmt := FDb.Prepare('DELETE FROM root_ignores WHERE root_id = ?;');
      try
        Stmt.BindInt64(1, RootId);
        Stmt.Exec;
      finally
        Stmt.Free;
      end;
    end;
    FDb.CommitTransaction;
  except
    FDb.RollbackTransaction;
    raise;
  end;
end;

{ TEntryRepository }

class function TEntryRepository.Create(Db: TSqliteDatabase): TEntryRepository;
begin
  Result.FDb := Db;
  Result.FStagingReady := False;
end;

function TEntryRepository.GetFileEntriesMap(RootId: Int64): TCachedFileMap;
var
  Stmt: TSqliteStatement;
  Cached: TCachedFileEntry;
begin
  Result := TCachedFileMap.Create;
  try
    Stmt := FDb.Prepare(
      'SELECT rel_path, size, mtime, sha256 FROM entries ' +
      'WHERE root_id = ? AND is_dir = 0;'
    );
    try
      Stmt.BindInt64(1, RootId);
      while Stmt.Step do
      begin
        Cached.Size := QWord(Stmt.ColumnInt64(1));
        Cached.Mtime := Stmt.ColumnInt64(2);
        Cached.Sha256 := Stmt.ColumnText(3);
        Result.AddOrSetValue(Stmt.ColumnText(0), Cached);
      end;
    finally
      Stmt.Free;
    end;
  except
    Result.Free;
    raise;
  end;
end;

function TEntryRepository.GetDirMtimesMap(RootId: Int64): TDirMtimeMap;
var
  Stmt: TSqliteStatement;
begin
  Result := TDirMtimeMap.Create;
  try
    Stmt := FDb.Prepare(
      'SELECT rel_path, mtime FROM entries ' +
      'WHERE root_id = ? AND is_dir = 1 AND rel_path != ''.'';'
    );
    try
      Stmt.BindInt64(1, RootId);
      while Stmt.Step do
        Result.AddOrSetValue(Stmt.ColumnText(0), Stmt.ColumnInt64(1));
    finally
      Stmt.Free;
    end;
  except
    Result.Free;
    raise;
  end;
end;

function TEntryRepository.HasCatalogedEntries(RootId: Int64): Boolean;
var
  Stmt: TSqliteStatement;
begin
  Stmt := FDb.Prepare(
    'SELECT 1 FROM entries WHERE root_id = ? AND rel_path != ''.'' LIMIT 1;'
  );
  try
    Stmt.BindInt64(1, RootId);
    Result := Stmt.Step;
  finally
    Stmt.Free;
  end;
end;

procedure TEntryRepository.ClearRootEntries(RootId: Int64);
var
  Stmt: TSqliteStatement;
begin
  Stmt := FDb.Prepare('DELETE FROM entries WHERE root_id = ?;');
  try
    Stmt.BindInt64(1, RootId);
    Stmt.Exec;
  finally
    Stmt.Free;
  end;
end;

procedure TEntryRepository.BindAndExecuteBatch(
  Stmt: TSqliteStatement;
  RootId: Int64;
  const Batch: TEntryArray
);
var
  I: SizeInt;
begin
  for I := 0 to High(Batch) do
  begin
    Stmt.Reset;
    Stmt.BindInt64(1, RootId);
    Stmt.BindText(2, Batch[I].RelPath);
    if Batch[I].ParentPath <> '' then
      Stmt.BindText(3, Batch[I].ParentPath)
    else
      Stmt.BindNull(3);
    Stmt.BindText(4, Batch[I].Name);
    if Batch[I].IsDir then
      Stmt.BindInt64(5, 1)
    else
      Stmt.BindInt64(5, 0);
    Stmt.BindInt64(6, Int64(Batch[I].Size));
    Stmt.BindInt64(7, Batch[I].Mtime);
    Stmt.BindText(8, Batch[I].Sha256);
    Stmt.Exec;
  end;
end;

procedure TEntryRepository.UpsertEntriesBatch(
  RootId: Int64;
  const Batch: TEntryArray
);
var
  Stmt: TSqliteStatement;
begin
  if Length(Batch) = 0 then
    Exit;
  FDb.BeginTransaction;
  try
    Stmt := FDb.Prepare(BuildEntryUpsertSql('entries'));
    try
      BindAndExecuteBatch(Stmt, RootId, Batch);
    finally
      Stmt.Free;
    end;
    FDb.CommitTransaction;
  except
    FDb.RollbackTransaction;
    raise;
  end;
end;

procedure TEntryRepository.EnsureStagingTable;
begin
  if FStagingReady then
    Exit;
  FDb.Exec(
    'CREATE TEMP TABLE IF NOT EXISTS sync_staged_entries (' +
    '  root_id     INTEGER NOT NULL,' +
    '  rel_path    TEXT NOT NULL,' +
    '  parent_path TEXT,' +
    '  name        TEXT NOT NULL,' +
    '  is_dir      INTEGER NOT NULL,' +
    '  size        INTEGER NOT NULL,' +
    '  mtime       INTEGER NOT NULL,' +
    '  sha256      TEXT NOT NULL,' +
    '  PRIMARY KEY(root_id, rel_path)' +
    ');'
  );
  FStagingReady := True;
end;

procedure TEntryRepository.StageEntriesBatch(
  RootId: Int64;
  const Batch: TEntryArray
);
var
  Stmt: TSqliteStatement;
begin
  if Length(Batch) = 0 then
    Exit;
  EnsureStagingTable;
  FDb.BeginTransaction;
  try
    Stmt := FDb.Prepare(BuildEntryUpsertSql('temp.sync_staged_entries'));
    try
      BindAndExecuteBatch(Stmt, RootId, Batch);
    finally
      Stmt.Free;
    end;
    FDb.CommitTransaction;
  except
    FDb.RollbackTransaction;
    raise;
  end;
end;

procedure TEntryRepository.ClearStagedEntries(RootId: Int64);
var
  Stmt: TSqliteStatement;
begin
  EnsureStagingTable;
  Stmt := FDb.Prepare(
    'DELETE FROM temp.sync_staged_entries WHERE root_id = ?;'
  );
  try
    Stmt.BindInt64(1, RootId);
    Stmt.Exec;
  finally
    Stmt.Free;
  end;
end;

procedure TEntryRepository.DeleteUnstagedEntries(RootId: Int64);
var
  Stmt: TSqliteStatement;
begin
  Stmt := FDb.Prepare(
    'DELETE FROM entries ' +
    'WHERE root_id = ? ' +
    '  AND NOT EXISTS (' +
    '    SELECT 1 FROM temp.sync_staged_entries s ' +
    '    WHERE s.root_id = entries.root_id ' +
    '      AND s.rel_path = entries.rel_path' +
    '  );'
  );
  try
    Stmt.BindInt64(1, RootId);
    Stmt.Exec;
  finally
    Stmt.Free;
  end;
end;

procedure TEntryRepository.UpsertFromStaging(RootId: Int64);
var
  Stmt: TSqliteStatement;
begin
  Stmt := FDb.Prepare(
    'INSERT INTO entries (' + EntryColumnsSql + ') ' +
    'SELECT ' + EntryColumnsSql + ' ' +
    'FROM temp.sync_staged_entries WHERE root_id = ? ' +
    EntryUpsertConflictSql
  );
  try
    Stmt.BindInt64(1, RootId);
    Stmt.Exec;
  finally
    Stmt.Free;
  end;
end;

procedure TEntryRepository.CommitStagedSync(const Params: TSyncSaveParams);
var
  RootRepo: TRootRepository;
begin
  EnsureStagingTable;
  RootRepo := TRootRepository.Create(FDb);
  FDb.BeginTransaction;
  try
    DeleteUnstagedEntries(Params.RootId);
    UpsertFromStaging(Params.RootId);
    RootRepo.UpdateLastSync(Params);
    FDb.CommitTransaction;
  except
    FDb.RollbackTransaction;
    raise;
  end;
  ClearStagedEntries(Params.RootId);
end;

procedure TEntryRepository.SaveSyncEntries(
  const Params: TSyncSaveParams;
  const AllEntries: TEntryArray
);
begin
  StageEntriesBatch(Params.RootId, AllEntries);
  CommitStagedSync(Params);
end;

function ReadSingleEntryRow(Stmt: TSqliteStatement): TEntry;
begin
  Result := Default(TEntry);
  Result.Id := Stmt.ColumnInt64(0);
  Result.RootId := Stmt.ColumnInt64(1);
  Result.RootName := Stmt.ColumnText(2);
  Result.RelPath := Stmt.ColumnText(3);
  DeriveEntryPath(Result.RelPath, Result.ParentPath, Result.Name);
  Result.IsDir := Stmt.ColumnInt(4) <> 0;
  Result.Size := QWord(Stmt.ColumnInt64(5));
  Result.Mtime := Stmt.ColumnInt64(6);
  Result.Sha256 := Stmt.ColumnText(7);
end;

function TEntryRepository.ReadEntries(Stmt: TSqliteStatement): TEntryArray;
var
  Count, Cap: SizeInt;
begin
  Result := nil;
  Count := 0;
  Cap := 64;
  SetLength(Result, Cap);
  while Stmt.Step do
  begin
    if Count >= Cap then
    begin
      Cap := Cap * 2;
      SetLength(Result, Cap);
    end;
    Result[Count] := ReadSingleEntryRow(Stmt);
    Inc(Count);
  end;
  SetLength(Result, Count);
end;

procedure TEntryRepository.ForEachEntryBatchByRootId(
  RootId: Int64;
  BatchSize: SizeUInt;
  OnBatch: TEntryBatchCallback
);
var
  Limit: SizeUInt;
  Stmt: TSqliteStatement;
  Buf: TEntryArray;
  Count: SizeUInt;
begin
  if BatchSize > 0 then
    Limit := BatchSize
  else
    Limit := 1000;
  Stmt := FDb.Prepare(EntrySelectSql + ' WHERE e.root_id = ?;');
  try
    Stmt.BindInt64(1, RootId);
    SetLength(Buf, Limit);
    Count := 0;
    while Stmt.Step do
    begin
      Buf[Count] := ReadSingleEntryRow(Stmt);
      Inc(Count);
      if Count >= Limit then
      begin
        OnBatch(Buf);
        Count := 0;
      end;
    end;
    if Count > 0 then
    begin
      SetLength(Buf, Count);
      OnBatch(Buf);
    end;
  finally
    Stmt.Free;
  end;
end;

function TEntryRepository.ListEntriesByRootId(
  RootId: Int64;
  const Filter: TListEntriesFilter
): TEntryArray;
var
  Sql: string;
  Stmt: TSqliteStatement;
  Idx: cint;
begin
  Sql := EntrySelectSql + ' WHERE e.root_id = ?' +
         BuildTypeFilterSql(Filter.TypeFilter, 'e.');
  if Filter.Subpath <> '' then
    Sql := Sql + ' AND ' + BuildSubpathSql(Filter.Subpath, Filter.UseGlob, 'e.');
  if Filter.HashPattern <> '' then
    Sql := Sql + ' AND e.sha256 LIKE ? ESCAPE ''\''';
  Sql := Sql + BuildEntrySortSql(Filter.SortField, False);

  Stmt := FDb.Prepare(Sql);
  try
    Idx := 1;
    Stmt.BindInt64(Idx, RootId);
    Inc(Idx);
    if Filter.Subpath <> '' then
      BindSubpath(Stmt, Idx, Filter.Subpath, Filter.UseGlob);
    if Filter.HashPattern <> '' then
    begin
      Stmt.BindText(Idx, UserPatternToLike(Filter.HashPattern));
      Inc(Idx);
    end;
    Result := ReadEntries(Stmt);
  finally
    Stmt.Free;
  end;
end;

function TEntryRepository.ListEntriesByPattern(
  const RootPattern: string;
  const Filter: TListEntriesFilter
): TEntryArray;
var
  Pat: TNamePattern;
  Sql: string;
  Stmt: TSqliteStatement;
  Idx: cint;
begin
  Pat.Text := RootPattern;
  Pat.UseGlob := Filter.UseGlob;

  Sql := EntrySelectSql + ' WHERE ' +
         BuildPatternMatchSql('r.name', Filter.UseGlob) +
         BuildTypeFilterSql(Filter.TypeFilter, 'e.');
  if Filter.Subpath <> '' then
    Sql := Sql + ' AND ' + BuildSubpathSql(Filter.Subpath, Filter.UseGlob, 'e.');
  if Filter.HashPattern <> '' then
    Sql := Sql + ' AND e.sha256 LIKE ? ESCAPE ''\''';
  Sql := Sql + BuildEntrySortSql(Filter.SortField, True);

  Stmt := FDb.Prepare(Sql);
  try
    Idx := 1;
    BindPatternMatch(Stmt, Idx, Pat);
    if Filter.Subpath <> '' then
      BindSubpath(Stmt, Idx, Filter.Subpath, Filter.UseGlob);
    if Filter.HashPattern <> '' then
    begin
      Stmt.BindText(Idx, UserPatternToLike(Filter.HashPattern));
      Inc(Idx);
    end;
    Result := ReadEntries(Stmt);
  finally
    Stmt.Free;
  end;
end;

function TEntryRepository.QueryGroupedEntries(
  const Filter: THashQueryFilter;
  const HavingClause: string
): TEntryArray;
var
  FilterSql, TargetSql, OneTarget, Sql: string;
  I: SizeInt;
  Stmt: TSqliteStatement;
  Idx: cint;
  Pat: TNamePattern;
begin
  FilterSql := 'e.rel_path != ''.''' +
               BuildTypeFilterSql(Filter.TypeFilter, 'e.');
  if Filter.SkipEmpty then
    FilterSql := FilterSql + ' AND e.size > 0 AND e.sha256 != ''' +
                 EmptyHash + '''';

  if Length(Filter.Targets) > 0 then
  begin
    TargetSql := '';
    for I := 0 to High(Filter.Targets) do
    begin
      if I > 0 then
        TargetSql := TargetSql + ' OR ';
      OneTarget := BuildPatternMatchSql('r.name', Filter.UseGlob);
      if Filter.Targets[I].HasSubpath and (Filter.Targets[I].Subpath <> '') then
        OneTarget := OneTarget + ' AND ' +
          BuildSubpathSql(Filter.Targets[I].Subpath, Filter.UseGlob, 'e.');
      TargetSql := TargetSql + '(' + OneTarget + ')';
    end;
    FilterSql := FilterSql + ' AND (' + TargetSql + ')';
  end;

  Sql :=
    'WITH scoped_entries AS (' +
    EntrySelectSql + ' WHERE ' + FilterSql +
    ') ' +
    'SELECT * FROM scoped_entries ' +
    'WHERE (is_dir, size, sha256) IN (' +
    '  SELECT is_dir, size, sha256 FROM scoped_entries ' +
    '  GROUP BY is_dir, size, sha256 ' +
    '  HAVING ' + HavingClause +
    ') ' +
    'ORDER BY size DESC, is_dir, sha256, root_name, rel_path ASC;';

  Stmt := FDb.Prepare(Sql);
  try
    Idx := 1;
    for I := 0 to High(Filter.Targets) do
    begin
      Pat.Text := Filter.Targets[I].RootName;
      Pat.UseGlob := Filter.UseGlob;
      BindPatternMatch(Stmt, Idx, Pat);
      if Filter.Targets[I].HasSubpath and (Filter.Targets[I].Subpath <> '') then
        BindSubpath(Stmt, Idx, Filter.Targets[I].Subpath, Filter.UseGlob);
    end;
    Result := ReadEntries(Stmt);
  finally
    Stmt.Free;
  end;
end;

function TEntryRepository.ListDuplicates(
  const Filter: THashQueryFilter
): TEntryArray;
begin
  Result := QueryGroupedEntries(Filter, 'COUNT(*) > 1');
end;

function TEntryRepository.ListUnique(
  const Filter: THashQueryFilter
): TEntryArray;
begin
  Result := QueryGroupedEntries(Filter, 'COUNT(*) = 1');
end;

end.
