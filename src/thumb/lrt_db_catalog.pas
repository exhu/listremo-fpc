unit lrt_db_catalog;

{$mode objfpc}{$H+}

interface

uses
  SysUtils, lr_model, lr_sqlite, lrt_model, lrt_db_repo;

type
  TCatalogLoadResult = record
    Candidates: TThumbCandidateArray;
    HadMissingTarget: Boolean;
  end;

  TCatalogCoverage = record
    TotalMediaHashes: QWord;
    CoveredHashes: QWord;
  end;

function OpenCatalogReadOnly(
  const CatalogDbPath: string;
  BusyTimeoutMs: Cardinal;
  out Db: TSqliteDatabase;
  out ErrMsg: string
): Boolean;
function LoadMediaCandidates(
  CatalogDb: TSqliteDatabase;
  const Targets: TStringArray;
  AllFlag, UseGlob: Boolean;
  MediaFilter: TMediaFilter
): TCatalogLoadResult;
function LoadReferencedSha256Set(CatalogDb: TSqliteDatabase): TStringBoolMap;
function ComputeCatalogCoverage(
  CatalogDb: TSqliteDatabase;
  const ThumbHashes: TStringBoolMap
): TCatalogCoverage;
function LoadCoveredCatalogPaths(
  CatalogDb: TSqliteDatabase;
  const ThumbHashes: TStringBoolMap
): TStringArray;

implementation

uses
  Classes, Generics.Collections,
  lr_pattern, lr_db_conn, lr_db_schema, lr_db_repo, lrt_storage;

function OpenCatalogReadOnly(
  const CatalogDbPath: string;
  BusyTimeoutMs: Cardinal;
  out Db: TSqliteDatabase;
  out ErrMsg: string
): Boolean;
begin
  Db := nil;
  ErrMsg := '';
  if (CatalogDbPath = '') or (not FileExists(CatalogDbPath)) then
  begin
    ErrMsg := 'Catalog database does not exist: ' + CatalogDbPath;
    Exit(False);
  end;
  try
    Db := OpenReadOnlyDatabase(CatalogDbPath, BusyTimeoutMs);
  except
    on E: Exception do
    begin
      ErrMsg := 'Failed to open catalog database: ' + E.Message;
      Exit(False);
    end;
  end;
  if (not TableExists(Db, 'roots')) or (not TableExists(Db, 'entries')) then
  begin
    Db.Free;
    Db := nil;
    ErrMsg := 'Catalog database is missing required tables.';
    Exit(False);
  end;
  Result := True;
end;

function LoadMediaCandidates(
  CatalogDb: TSqliteDatabase;
  const Targets: TStringArray;
  AllFlag, UseGlob: Boolean;
  MediaFilter: TMediaFilter
): TCatalogLoadResult;
var
  RootRepo: TRootRepository;
  EntryRepo: TEntryRepository;
  RootPathMap: specialize TDictionary<Int64, string>;
  AllRoots: TRootArray;
  CandIdxMap: specialize TDictionary<string, SizeInt>;
  I, J, Idx: SizeInt;
  Filter: TListEntriesFilter;
  Entries: TEntryArray;
  Spec: TTargetSpec;
  Root: TRoot;
  RootPath, FullDiskPath: string;
  Src: TThumbSourceFile;
  SL: SizeInt;

  procedure AddEntries(const Batch: TEntryArray);
  var
    K, CIdx: SizeInt;
  begin
    for K := 0 to High(Batch) do
    begin
      if Batch[K].IsDir then
        Continue;
      if (Batch[K].Sha256 = '') or (Batch[K].Sha256 = EmptyHash) then
        Continue;
      if not IsSupportedMediaName(Batch[K].Name, MediaFilter) then
        Continue;
      if not RootPathMap.TryGetValue(Batch[K].RootId, RootPath) then
        Continue;
      FullDiskPath := ResolveExternalPath(RootPath, Batch[K].RelPath);
      Src.FullPath := FullDiskPath;
      Src.Size := Batch[K].Size;
      Src.Mtime := Batch[K].Mtime;

      if not CandIdxMap.TryGetValue(Batch[K].Sha256, CIdx) then
      begin
        CIdx := Length(Result.Candidates);
        SetLength(Result.Candidates, CIdx + 1);
        Result.Candidates[CIdx].Sha256 := Batch[K].Sha256;
        Result.Candidates[CIdx].Sources := nil;
        CandIdxMap.Add(Batch[K].Sha256, CIdx);
      end;
      SL := Length(Result.Candidates[CIdx].Sources);
      SetLength(Result.Candidates[CIdx].Sources, SL + 1);
      Result.Candidates[CIdx].Sources[SL] := Src;
    end;
  end;

begin
  Result := Default(TCatalogLoadResult);
  RootRepo := TRootRepository.Create(CatalogDb);
  EntryRepo := TEntryRepository.Create(CatalogDb);
  RootPathMap := specialize TDictionary<Int64, string>.Create;
  CandIdxMap := specialize TDictionary<string, SizeInt>.Create;
  try
    AllRoots := RootRepo.ListRoots;
    for I := 0 to High(AllRoots) do
      RootPathMap.AddOrSetValue(AllRoots[I].Id, AllRoots[I].Path);

    Filter := Default(TListEntriesFilter);
    Filter.TypeFilter := etFile;
    Filter.SortField := sfPath;
    Filter.UseGlob := UseGlob;

    if AllFlag then
    begin
      if UseGlob then
        Entries := EntryRepo.ListEntriesByPattern('*', Filter)
      else
        Entries := EntryRepo.ListEntriesByPattern('%', Filter);
      AddEntries(Entries);
    end
    else
    begin
      for I := 0 to High(Targets) do
      begin
        Spec := TTargetSpec.Parse(Targets[I], UseGlob);
        Filter.Subpath := Spec.Subpath;
        if IsWildcardPattern(Spec.RootName, UseGlob) then
        begin
          Entries := EntryRepo.ListEntriesByPattern(Spec.RootName, Filter);
          AddEntries(Entries);
        end
        else
        begin
          if not RootRepo.FindByName(
            UnescapePatternEscapes(Spec.RootName), Root
          ) then
          begin
            WriteLn(StdErr, Format(
              'Error: Root ''%s'' not found.', [Spec.RootName]
            ));
            Result.HadMissingTarget := True;
            Continue;
          end;
          Entries := EntryRepo.ListEntriesByRootId(Root.Id, Filter);
          AddEntries(Entries);
        end;
      end;
    end;
  finally
    CandIdxMap.Free;
    RootPathMap.Free;
  end;
end;

function LoadReferencedSha256Set(CatalogDb: TSqliteDatabase): TStringBoolMap;
var
  Stmt: TSqliteStatement;
begin
  Result := TStringBoolMap.Create;
  try
    Stmt := CatalogDb.Prepare(
      'SELECT DISTINCT sha256 FROM entries ' +
      'WHERE is_dir = 0 AND sha256 != ''0'';'
    );
    try
      while Stmt.Step do
        Result.AddOrSetValue(Stmt.ColumnText(0), True);
    finally
      Stmt.Free;
    end;
  except
    Result.Free;
    raise;
  end;
end;

function ComputeCatalogCoverage(
  CatalogDb: TSqliteDatabase;
  const ThumbHashes: TStringBoolMap
): TCatalogCoverage;
var
  Stmt: TSqliteStatement;
  Seen: TStringBoolMap;
  Hash, Name: string;
  Dummy: Boolean;
begin
  Result := Default(TCatalogCoverage);
  Seen := TStringBoolMap.Create;
  try
    Stmt := CatalogDb.Prepare(
      'SELECT sha256, name FROM entries WHERE is_dir = 0 AND sha256 != ''0'';'
    );
    try
      while Stmt.Step do
      begin
        Name := Stmt.ColumnText(1);
        if not IsSupportedMediaName(Name, mfAll) then
          Continue;
        Hash := Stmt.ColumnText(0);
        if Seen.TryGetValue(Hash, Dummy) then
          Continue;
        Seen.Add(Hash, True);
        Inc(Result.TotalMediaHashes);
        if ThumbHashes.TryGetValue(Hash, Dummy) then
          Inc(Result.CoveredHashes);
      end;
    finally
      Stmt.Free;
    end;
  finally
    Seen.Free;
  end;
end;

function LoadCoveredCatalogPaths(
  CatalogDb: TSqliteDatabase;
  const ThumbHashes: TStringBoolMap
): TStringArray;
var
  Stmt: TSqliteStatement;
  Cnt, Cap: SizeInt;
  Hash, RName, RelPath: string;
  Dummy: Boolean;
begin
  Result := nil;
  Stmt := CatalogDb.Prepare(
    'SELECT r.name, e.rel_path, e.sha256 ' +
    'FROM entries e JOIN roots r ON r.id = e.root_id ' +
    'WHERE e.is_dir = 0 AND e.sha256 != ''0'' ' +
    'ORDER BY r.name ASC, e.rel_path ASC;'
  );
  try
    Cnt := 0;
    Cap := 64;
    SetLength(Result, Cap);
    while Stmt.Step do
    begin
      Hash := Stmt.ColumnText(2);
      if not ThumbHashes.TryGetValue(Hash, Dummy) then
        Continue;
      RName := Stmt.ColumnText(0);
      RelPath := Stmt.ColumnText(1);
      if Cnt >= Cap then
      begin
        Cap := Cap * 2;
        SetLength(Result, Cap);
      end;
      Result[Cnt] := RName + ':/' + RelPath;
      Inc(Cnt);
    end;
    SetLength(Result, Cnt);
  finally
    Stmt.Free;
  end;
end;

end.
