unit lrt_cmd_status;

{$mode objfpc}{$H+}

interface

uses
  lr_model, lrt_cli_context;

function HandleThumbStatusCommand(
  var Ctx: TThumbContext;
  const Args: TStringArray
): Integer;

implementation

uses
  SysUtils, lr_args, lr_sqlite, lr_out_units,
  lrt_model, lrt_db_repo, lrt_db_catalog;

function HandleThumbStatusCommand(
  var Ctx: TThumbContext;
  const Args: TStringArray
): Integer;
var
  Cur: TArgCursor;
  ShowPaths: Boolean;
  Repo: TThumbRepository;
  Stats: TThumbStats;
  I: SizeInt;
  CatalogDb: TSqliteDatabase;
  ErrMsg: string;
  ThumbHashes: TStringBoolMap;
  Cov: TCatalogCoverage;
  Paths: TStringArray;
begin
  ShowPaths := False;
  Cur := TArgCursor.Create(Args);
  while not Cur.Empty do
  begin
    if Cur.MatchFlag('--paths') then
      ShowPaths := True
    else
    begin
      WriteLn(StdErr, Format('Error: Unknown option ''%s'' for status.', [Cur.Front]));
      Exit(1);
    end;
  end;

  Repo := TThumbRepository.Create(Ctx.DbCtx.Db);
  Stats := Repo.GetStats;

  WriteLn(Format('Thumbnails DB: %s', [Ctx.DbCtx.DbPath]));
  WriteLn(Format('External dir:  %s', [Ctx.DataDir]));
  WriteLn(Format(
    'Total: %d thumbnail(s) (%d inline / %s, %d external / %s)',
    [
      Stats.TotalCount,
      Stats.DbCount, FormatSizeHuman(Stats.DbBytes),
      Stats.DirCount, FormatSizeHuman(Stats.DirBytes)
    ]
  ));

  if Length(Stats.Rows) > 0 then
  begin
    WriteLn;
    WriteLn('Breakdown:');
    for I := 0 to High(Stats.Rows) do
      WriteLn(Format('  %4dpx  %-4s  %-3s  %8d  %s', [
        Stats.Rows[I].MaxSize,
        ThumbFormatName(Stats.Rows[I].Format),
        StorageKindName(Stats.Rows[I].StorageKind),
        Stats.Rows[I].Count,
        FormatSizeHuman(Stats.Rows[I].TotalBytes)
      ]));
  end;

  if OpenCatalogReadOnly(
    Ctx.CatalogDbPath, Ctx.DbCtx.BusyTimeoutMs, CatalogDb, ErrMsg
  ) then
  begin
    try
      ThumbHashes := Repo.LoadAllSha256Set;
      try
        Cov := ComputeCatalogCoverage(CatalogDb, ThumbHashes);
        WriteLn(Format(
          'Catalog coverage: %d / %d unique media file(s)',
          [Cov.CoveredHashes, Cov.TotalMediaHashes]
        ));
        if ShowPaths then
        begin
          Paths := LoadCoveredCatalogPaths(CatalogDb, ThumbHashes);
          WriteLn;
          WriteLn(Format('Covered paths (%d):', [Length(Paths)]));
          for I := 0 to High(Paths) do
            WriteLn('  ', Paths[I]);
        end;
      finally
        ThumbHashes.Free;
      end;
    finally
      CatalogDb.Free;
    end;
  end
  else if ShowPaths then
  begin
    WriteLn(StdErr, 'Error: ', ErrMsg);
    Exit(1);
  end;

  Result := 0;
end;

end.
