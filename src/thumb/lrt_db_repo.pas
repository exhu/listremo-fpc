unit lrt_db_repo;

{$mode objfpc}{$H+}
{$modeswitch advancedrecords}

interface

uses
  SysUtils, ctypes, Generics.Collections,
  lr_model, lr_sqlite, lrt_model;

type
  TThumbQuery = record
    Sha256: string;
    MaxSize: Cardinal;
    HasSize: Boolean;
    Format: TThumbFormat;
    HasFormat: Boolean;
  end;

  TThumbVariant = record
    MaxSize: Cardinal;
    Format: TThumbFormat;
  end;
  TThumbVariantArray = array of TThumbVariant;

  TStringBoolMap = specialize TDictionary<string, Boolean>;
  TThumbExistingMap = specialize TDictionary<string, TThumbExisting>;

  TThumbRepository = record
  private
    FDb: TSqliteDatabase;
    function ListVariants(const Query: TThumbQuery): TThumbVariantArray;
    procedure BuildDeleteWhere(
      const Filter: TThumbDeleteFilter;
      out WhereSql: string
    );
    procedure BindDeleteFilter(
      Stmt: TSqliteStatement;
      const Filter: TThumbDeleteFilter
    );
  public
    class function Create(Db: TSqliteDatabase): TThumbRepository; static;
    function GetThumbnail(
      const Key: TThumbKey;
      out Rec: TThumbRecord
    ): Boolean;
    function LoadMatchingHashes(const Filter: TThumbQuery): TStringBoolMap;
    function FindBestThumbnail(
      const Query: TThumbQuery;
      out Rec: TThumbRecord
    ): Boolean;
    function LoadAllExisting: TThumbExistingMap;
    function LoadAllSha256Set: TStringBoolMap;
    function LoadAllExternalRelPaths: TStringBoolMap;
    procedure UpsertBatch(const Records: TThumbRecordArray);
    function PlanDelete(const Filter: TThumbDeleteFilter): TThumbDeletePlan;
    function DeleteMatching(
      const Filter: TThumbDeleteFilter
    ): TThumbDeleteResult;
    function DeleteBySha256List(
      const Hashes: TStringArray
    ): TThumbDeleteResult;
    function GetStats: TThumbStats;
  end;

function ThumbFormatRank(Fmt: TThumbFormat): Integer;
function PickBestThumbVariant(
  const Variants: TThumbVariantArray;
  TargetSize: Cardinal = DefaultThumbSize
): TThumbVariant;

implementation

function ThumbFormatRank(Fmt: TThumbFormat): Integer;
begin
  case Fmt of
    tfWebp: Result := 0;
    tfJpeg: Result := 1;
    tfPng:  Result := 2;
    tfJxl:  Result := 3;
  end;
end;

function IsBetterVariant(
  const Cand, Best: TThumbVariant;
  TargetSize: Cardinal
): Boolean;
var
  CandDiff, BestDiff: Int64;
  CandRank, BestRank: Integer;
begin
  CandDiff := Abs(Int64(Cand.MaxSize) - Int64(TargetSize));
  BestDiff := Abs(Int64(Best.MaxSize) - Int64(TargetSize));
  if CandDiff <> BestDiff then
    Exit(CandDiff < BestDiff);
  if Cand.MaxSize <> Best.MaxSize then
    Exit(Cand.MaxSize > Best.MaxSize);
  CandRank := ThumbFormatRank(Cand.Format);
  BestRank := ThumbFormatRank(Best.Format);
  Result := CandRank < BestRank;
end;

function PickBestThumbVariant(
  const Variants: TThumbVariantArray;
  TargetSize: Cardinal
): TThumbVariant;
var
  I: SizeInt;
begin
  Assert(Length(Variants) > 0, 'variants cannot be empty');
  Result := Variants[0];
  for I := 1 to High(Variants) do
    if IsBetterVariant(Variants[I], Result, TargetSize) then
      Result := Variants[I];
end;

class function TThumbRepository.Create(Db: TSqliteDatabase): TThumbRepository;
begin
  Result.FDb := Db;
end;

function TThumbRepository.GetThumbnail(
  const Key: TThumbKey;
  out Rec: TThumbRecord
): Boolean;
var
  Stmt: TSqliteStatement;
begin
  Rec := Default(TThumbRecord);
  Stmt := FDb.Prepare(
    'SELECT sha256, max_size, format, width, height, byte_size, ' +
    '       quality, storage_kind, rel_path, data, created_at ' +
    'FROM thumbnails ' +
    'WHERE sha256 = ? AND max_size = ? AND format = ? ' +
    'LIMIT 1;'
  );
  try
    Stmt.BindText(1, Key.Sha256);
    Stmt.BindInt64(2, Int64(Key.MaxSize));
    Stmt.BindText(3, ThumbFormatName(Key.Format));
    if not Stmt.Step then
      Exit(False);
    Rec.Sha256 := Stmt.ColumnText(0);
    Rec.MaxSize := Cardinal(Stmt.ColumnInt64(1));
    ParseThumbFormat(Stmt.ColumnText(2), Rec.Format);
    Rec.Width := Cardinal(Stmt.ColumnInt64(3));
    Rec.Height := Cardinal(Stmt.ColumnInt64(4));
    Rec.ByteSize := QWord(Stmt.ColumnInt64(5));
    Rec.Quality := Cardinal(Stmt.ColumnInt64(6));
    ParseStorageKind(Stmt.ColumnText(7), Rec.StorageKind);
    if Rec.StorageKind = skDir then
      Rec.RelPath := Stmt.ColumnText(8)
    else
      Rec.Data := Stmt.ColumnBlob(9);
    Rec.CreatedAt := Stmt.ColumnInt64(10);
    Result := True;
  finally
    Stmt.Free;
  end;
end;

function TThumbRepository.LoadMatchingHashes(
  const Filter: TThumbQuery
): TStringBoolMap;
var
  Sql: string;
  Stmt: TSqliteStatement;
  Idx: cint;
begin
  Result := TStringBoolMap.Create;
  try
    Sql := 'SELECT DISTINCT sha256 FROM thumbnails WHERE 1 = 1';
    if Filter.HasSize then
      Sql := Sql + ' AND max_size = ?';
    if Filter.HasFormat then
      Sql := Sql + ' AND format = ?';
    Sql := Sql + ';';

    Stmt := FDb.Prepare(Sql);
    try
      Idx := 1;
      if Filter.HasSize then
      begin
        Stmt.BindInt64(Idx, Int64(Filter.MaxSize));
        Inc(Idx);
      end;
      if Filter.HasFormat then
      begin
        Stmt.BindText(Idx, ThumbFormatName(Filter.Format));
        Inc(Idx);
      end;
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

function TThumbRepository.ListVariants(
  const Query: TThumbQuery
): TThumbVariantArray;
var
  Sql: string;
  Stmt: TSqliteStatement;
  Idx: cint;
  Cnt, Cap: SizeInt;
  Fmt: TThumbFormat;
begin
  Result := nil;
  Sql := 'SELECT max_size, format FROM thumbnails WHERE sha256 = ?';
  if Query.HasSize then
    Sql := Sql + ' AND max_size = ?';
  if Query.HasFormat then
    Sql := Sql + ' AND format = ?';
  Sql := Sql + ';';

  Stmt := FDb.Prepare(Sql);
  try
    Idx := 1;
    Stmt.BindText(Idx, Query.Sha256);
    Inc(Idx);
    if Query.HasSize then
    begin
      Stmt.BindInt64(Idx, Int64(Query.MaxSize));
      Inc(Idx);
    end;
    if Query.HasFormat then
    begin
      Stmt.BindText(Idx, ThumbFormatName(Query.Format));
      Inc(Idx);
    end;

    Cnt := 0;
    Cap := 8;
    SetLength(Result, Cap);
    while Stmt.Step do
    begin
      if not ParseThumbFormat(Stmt.ColumnText(1), Fmt) then
        Continue;
      if Cnt >= Cap then
      begin
        Cap := Cap * 2;
        SetLength(Result, Cap);
      end;
      Result[Cnt].MaxSize := Cardinal(Stmt.ColumnInt64(0));
      Result[Cnt].Format := Fmt;
      Inc(Cnt);
    end;
    SetLength(Result, Cnt);
  finally
    Stmt.Free;
  end;
end;

function TThumbRepository.FindBestThumbnail(
  const Query: TThumbQuery;
  out Rec: TThumbRecord
): Boolean;
var
  Key: TThumbKey;
  Variants: TThumbVariantArray;
  Best: TThumbVariant;
  Target: Cardinal;
begin
  if Query.HasSize and Query.HasFormat then
  begin
    Key.Sha256 := Query.Sha256;
    Key.MaxSize := Query.MaxSize;
    Key.Format := Query.Format;
    Exit(GetThumbnail(Key, Rec));
  end;
  Variants := ListVariants(Query);
  if Length(Variants) = 0 then
  begin
    Rec := Default(TThumbRecord);
    Exit(False);
  end;
  if Query.HasSize then
    Target := Query.MaxSize
  else
    Target := DefaultThumbSize;
  Best := PickBestThumbVariant(Variants, Target);
  Key.Sha256 := Query.Sha256;
  Key.MaxSize := Best.MaxSize;
  Key.Format := Best.Format;
  Result := GetThumbnail(Key, Rec);
end;

function TThumbRepository.LoadAllExisting: TThumbExistingMap;
var
  Stmt: TSqliteStatement;
  Ex: TThumbExisting;
begin
  Result := TThumbExistingMap.Create;
  try
    Stmt := FDb.Prepare(
      'SELECT sha256, max_size, format, storage_kind, rel_path FROM thumbnails;'
    );
    try
      while Stmt.Step do
      begin
        Ex := Default(TThumbExisting);
        Ex.Key.Sha256 := Stmt.ColumnText(0);
        Ex.Key.MaxSize := Cardinal(Stmt.ColumnInt64(1));
        if not ParseThumbFormat(Stmt.ColumnText(2), Ex.Key.Format) then
          Continue;
        if not ParseStorageKind(Stmt.ColumnText(3), Ex.StorageKind) then
          Continue;
        if Ex.StorageKind = skDir then
          Ex.RelPath := Stmt.ColumnText(4);
        Result.AddOrSetValue(Ex.Key.ToMapKey, Ex);
      end;
    finally
      Stmt.Free;
    end;
  except
    Result.Free;
    raise;
  end;
end;

function TThumbRepository.LoadAllSha256Set: TStringBoolMap;
var
  Stmt: TSqliteStatement;
begin
  Result := TStringBoolMap.Create;
  try
    Stmt := FDb.Prepare('SELECT DISTINCT sha256 FROM thumbnails;');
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

function TThumbRepository.LoadAllExternalRelPaths: TStringBoolMap;
var
  Stmt: TSqliteStatement;
begin
  Result := TStringBoolMap.Create;
  try
    Stmt := FDb.Prepare(
      'SELECT rel_path FROM thumbnails ' +
      'WHERE storage_kind = ''dir'' AND rel_path IS NOT NULL;'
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

procedure TThumbRepository.UpsertBatch(const Records: TThumbRecordArray);
var
  Stmt: TSqliteStatement;
  I: SizeInt;
begin
  if Length(Records) = 0 then
    Exit;
  FDb.BeginTransaction;
  try
    Stmt := FDb.Prepare(
      'INSERT INTO thumbnails (' +
      '  sha256, max_size, format, width, height, byte_size, ' +
      '  quality, storage_kind, rel_path, data, created_at' +
      ') VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?) ' +
      'ON CONFLICT(sha256, max_size, format) DO UPDATE SET ' +
      '  width = excluded.width, ' +
      '  height = excluded.height, ' +
      '  byte_size = excluded.byte_size, ' +
      '  quality = excluded.quality, ' +
      '  storage_kind = excluded.storage_kind, ' +
      '  rel_path = excluded.rel_path, ' +
      '  data = excluded.data, ' +
      '  created_at = excluded.created_at;'
    );
    try
      for I := 0 to High(Records) do
      begin
        Stmt.Reset;
        Stmt.BindText(1, Records[I].Sha256);
        Stmt.BindInt64(2, Int64(Records[I].MaxSize));
        Stmt.BindText(3, ThumbFormatName(Records[I].Format));
        Stmt.BindInt64(4, Int64(Records[I].Width));
        Stmt.BindInt64(5, Int64(Records[I].Height));
        Stmt.BindInt64(6, Int64(Records[I].ByteSize));
        Stmt.BindInt64(7, Int64(Records[I].Quality));
        Stmt.BindText(8, StorageKindName(Records[I].StorageKind));
        if Records[I].StorageKind = skDir then
        begin
          Stmt.BindText(9, Records[I].RelPath);
          Stmt.BindNull(10);
        end
        else
        begin
          Stmt.BindNull(9);
          Stmt.BindBlob(10, Records[I].Data);
        end;
        Stmt.BindInt64(11, Records[I].CreatedAt);
        Stmt.Exec;
      end;
    finally
      Stmt.Free;
    end;
    FDb.CommitTransaction;
  except
    FDb.RollbackTransaction;
    raise;
  end;
end;

procedure TThumbRepository.BuildDeleteWhere(
  const Filter: TThumbDeleteFilter;
  out WhereSql: string
);
var
  I: SizeInt;
  Placeholders: string;
begin
  WhereSql := 'WHERE 1 = 1';
  if Length(Filter.Sizes) > 0 then
  begin
    Placeholders := '';
    for I := 0 to High(Filter.Sizes) do
    begin
      if I > 0 then
        Placeholders := Placeholders + ',';
      Placeholders := Placeholders + '?';
    end;
    WhereSql := WhereSql + ' AND max_size IN (' + Placeholders + ')';
  end;
  if Length(Filter.Formats) > 0 then
  begin
    Placeholders := '';
    for I := 0 to High(Filter.Formats) do
    begin
      if I > 0 then
        Placeholders := Placeholders + ',';
      Placeholders := Placeholders + '?';
    end;
    WhereSql := WhereSql + ' AND format IN (' + Placeholders + ')';
  end;
  if Filter.Storage = sfDb then
    WhereSql := WhereSql + ' AND storage_kind = ''db'''
  else if Filter.Storage = sfDir then
    WhereSql := WhereSql + ' AND storage_kind = ''dir''';
end;

procedure TThumbRepository.BindDeleteFilter(
  Stmt: TSqliteStatement;
  const Filter: TThumbDeleteFilter
);
var
  I: SizeInt;
  Idx: cint;
begin
  Idx := 1;
  for I := 0 to High(Filter.Sizes) do
  begin
    Stmt.BindInt64(Idx, Int64(Filter.Sizes[I]));
    Inc(Idx);
  end;
  for I := 0 to High(Filter.Formats) do
  begin
    Stmt.BindText(Idx, ThumbFormatName(Filter.Formats[I]));
    Inc(Idx);
  end;
end;

function TThumbRepository.PlanDelete(
  const Filter: TThumbDeleteFilter
): TThumbDeletePlan;
var
  WhereSql: string;
  Stmt: TSqliteStatement;
begin
  Result := Default(TThumbDeletePlan);
  BuildDeleteWhere(Filter, WhereSql);
  Stmt := FDb.Prepare(
    'SELECT storage_kind, COUNT(*), COALESCE(SUM(byte_size), 0) ' +
    'FROM thumbnails ' + WhereSql + ' GROUP BY storage_kind;'
  );
  try
    BindDeleteFilter(Stmt, Filter);
    while Stmt.Step do
    begin
      if Stmt.ColumnText(0) = 'db' then
      begin
        Result.DbCount := QWord(Stmt.ColumnInt64(1));
        Result.DbBytes := QWord(Stmt.ColumnInt64(2));
      end
      else
      begin
        Result.DirCount := QWord(Stmt.ColumnInt64(1));
        Result.DirBytes := QWord(Stmt.ColumnInt64(2));
      end;
    end;
  finally
    Stmt.Free;
  end;
end;

function TThumbRepository.DeleteMatching(
  const Filter: TThumbDeleteFilter
): TThumbDeleteResult;
var
  WhereSql: string;
  SelStmt, DelStmt: TSqliteStatement;
  Cnt, Cap: SizeInt;
begin
  Result := Default(TThumbDeleteResult);
  BuildDeleteWhere(Filter, WhereSql);

  FDb.BeginTransaction;
  try
    SelStmt := FDb.Prepare(
      'SELECT rel_path FROM thumbnails ' + WhereSql +
      ' AND storage_kind = ''dir'' AND rel_path IS NOT NULL;'
    );
    try
      BindDeleteFilter(SelStmt, Filter);
      Cnt := 0;
      Cap := 16;
      SetLength(Result.ExternalRelPaths, Cap);
      while SelStmt.Step do
      begin
        if Cnt >= Cap then
        begin
          Cap := Cap * 2;
          SetLength(Result.ExternalRelPaths, Cap);
        end;
        Result.ExternalRelPaths[Cnt] := SelStmt.ColumnText(0);
        Inc(Cnt);
      end;
      SetLength(Result.ExternalRelPaths, Cnt);
    finally
      SelStmt.Free;
    end;

    DelStmt := FDb.Prepare('DELETE FROM thumbnails ' + WhereSql + ';');
    try
      BindDeleteFilter(DelStmt, Filter);
      DelStmt.Exec;
      Result.RemovedRows := QWord(FDb.Changes);
    finally
      DelStmt.Free;
    end;
    FDb.CommitTransaction;
  except
    FDb.RollbackTransaction;
    raise;
  end;
end;

function TThumbRepository.DeleteBySha256List(
  const Hashes: TStringArray
): TThumbDeleteResult;
var
  SelStmt, DelStmt: TSqliteStatement;
  I, Cnt, Cap: SizeInt;
begin
  Result := Default(TThumbDeleteResult);
  if Length(Hashes) = 0 then
    Exit;

  FDb.BeginTransaction;
  try
    SelStmt := FDb.Prepare(
      'SELECT rel_path FROM thumbnails ' +
      'WHERE sha256 = ? AND storage_kind = ''dir'' AND rel_path IS NOT NULL;'
    );
    DelStmt := FDb.Prepare('DELETE FROM thumbnails WHERE sha256 = ?;');
    try
      Cnt := 0;
      Cap := 16;
      SetLength(Result.ExternalRelPaths, Cap);
      for I := 0 to High(Hashes) do
      begin
        SelStmt.Reset;
        SelStmt.BindText(1, Hashes[I]);
        while SelStmt.Step do
        begin
          if Cnt >= Cap then
          begin
            Cap := Cap * 2;
            SetLength(Result.ExternalRelPaths, Cap);
          end;
          Result.ExternalRelPaths[Cnt] := SelStmt.ColumnText(0);
          Inc(Cnt);
        end;

        DelStmt.Reset;
        DelStmt.BindText(1, Hashes[I]);
        DelStmt.Exec;
        Inc(Result.RemovedRows, QWord(FDb.Changes));
      end;
      SetLength(Result.ExternalRelPaths, Cnt);
    finally
      DelStmt.Free;
      SelStmt.Free;
    end;
    FDb.CommitTransaction;
  except
    FDb.RollbackTransaction;
    raise;
  end;
end;

function TThumbRepository.GetStats: TThumbStats;
var
  Stmt: TSqliteStatement;
  Cnt, Cap: SizeInt;
  Row: TThumbStatsRow;
begin
  Result := Default(TThumbStats);
  Stmt := FDb.Prepare(
    'SELECT max_size, format, storage_kind, COUNT(*), ' +
    '       COALESCE(SUM(byte_size), 0) ' +
    'FROM thumbnails ' +
    'GROUP BY max_size, format, storage_kind ' +
    'ORDER BY max_size ASC, format ASC, storage_kind ASC;'
  );
  try
    Cnt := 0;
    Cap := 16;
    SetLength(Result.Rows, Cap);
    while Stmt.Step do
    begin
      Row := Default(TThumbStatsRow);
      Row.MaxSize := Cardinal(Stmt.ColumnInt64(0));
      if not ParseThumbFormat(Stmt.ColumnText(1), Row.Format) then
        Continue;
      if not ParseStorageKind(Stmt.ColumnText(2), Row.StorageKind) then
        Continue;
      Row.Count := QWord(Stmt.ColumnInt64(3));
      Row.TotalBytes := QWord(Stmt.ColumnInt64(4));

      if Cnt >= Cap then
      begin
        Cap := Cap * 2;
        SetLength(Result.Rows, Cap);
      end;
      Result.Rows[Cnt] := Row;
      Inc(Cnt);

      Inc(Result.TotalCount, Row.Count);
      if Row.StorageKind = skDb then
      begin
        Inc(Result.DbCount, Row.Count);
        Inc(Result.DbBytes, Row.TotalBytes);
      end
      else
      begin
        Inc(Result.DirCount, Row.Count);
        Inc(Result.DirBytes, Row.TotalBytes);
      end;
    end;
    SetLength(Result.Rows, Cnt);
  finally
    Stmt.Free;
  end;
end;

end.
