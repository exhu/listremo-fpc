unit lrt_cmd_prune;

{$mode objfpc}{$H+}

interface

uses
  lr_model, lrt_cli_context;

function HandleThumbPruneCommand(
  var Ctx: TThumbContext;
  const Args: TStringArray
): Integer;

implementation

uses
  SysUtils, BaseUnix,
  lr_args, lr_sqlite, lr_cli_context, lr_out_units,
  lrt_model, lrt_storage, lrt_db_repo, lrt_db_catalog;

procedure CollectOrphanFiles(
  const BaseDir, RelPrefix: string;
  const KnownRelPaths: TStringBoolMap;
  var Orphans: TStringArray
);
var
  DirPath, ChildName, ChildRel, ChildFull: string;
  Dir: PDir;
  Ent: PDirEnt;
  St: Stat;
  Dummy: Boolean;
begin
  if RelPrefix = '' then
    DirPath := BaseDir
  else
    DirPath := ResolveExternalPath(BaseDir, RelPrefix);

  Dir := fpOpenDir(PAnsiChar(DirPath));
  if Dir = nil then
    Exit;
  try
    while True do
    begin
      Ent := fpReadDir(Dir^);
      if Ent = nil then
        Break;
      ChildName := string(PAnsiChar(@Ent^.d_name[0]));
      if (ChildName = '.') or (ChildName = '..') then
        Continue;
      if RelPrefix = '' then
        ChildRel := ChildName
      else
        ChildRel := RelPrefix + '/' + ChildName;
      ChildFull := ResolveExternalPath(BaseDir, ChildRel);

      FillChar(St, SizeOf(St), 0);
      if fpLStat(PAnsiChar(ChildFull), St) <> 0 then
        Continue;
      if fpS_ISDIR(St.st_mode) then
        CollectOrphanFiles(BaseDir, ChildRel, KnownRelPaths, Orphans)
      else if fpS_ISREG(St.st_mode) then
      begin
        if not KnownRelPaths.TryGetValue(ChildRel, Dummy) then
        begin
          SetLength(Orphans, Length(Orphans) + 1);
          Orphans[High(Orphans)] := ChildRel;
        end;
      end;
    end;
  finally
    fpCloseDir(Dir^);
  end;
end;

function HandleThumbPruneCommand(
  var Ctx: TThumbContext;
  const Args: TStringArray
): Integer;
var
  Cur: TArgCursor;
  DryRun, OrphansOnly, DoVacuum, NoBackup: Boolean;
  CatalogDb: TSqliteDatabase;
  ErrMsg: string;
  Repo: TThumbRepository;
  ThumbHashes, RefHashes, KnownRelPaths: TStringBoolMap;
  UnrefHashes, Orphans: TStringArray;
  Hash: string;
  Dummy: Boolean;
  DelRes: TThumbDeleteResult;
  ExtSum, OrphSum: TExternalRemoveSummary;
begin
  DryRun := False;
  OrphansOnly := False;
  DoVacuum := False;
  NoBackup := False;

  Cur := TArgCursor.Create(Args);
  while not Cur.Empty do
  begin
    if Cur.MatchFlag('--dry-run') then
      DryRun := True
    else if Cur.MatchFlag('--orphans-only') then
      OrphansOnly := True
    else if Cur.MatchFlag('--vacuum') then
      DoVacuum := True
    else if Cur.MatchFlag('--no-backup') then
      NoBackup := True
    else
    begin
      WriteLn(StdErr, Format('Error: Unknown option ''%s'' for prune.', [Cur.Front]));
      Exit(1);
    end;
  end;

  if (not DryRun) and (not OrphansOnly) and
     (not RequireThumbsWritable(Ctx.DbCtx)) then
    Exit(1);

  Repo := TThumbRepository.Create(Ctx.DbCtx.Db);
  UnrefHashes := nil;
  if not OrphansOnly then
  begin
    if not OpenCatalogReadOnly(
      Ctx.CatalogDbPath, Ctx.DbCtx.BusyTimeoutMs, CatalogDb, ErrMsg
    ) then
    begin
      WriteLn(StdErr, 'Error: ', ErrMsg);
      Exit(1);
    end;
    try
      RefHashes := LoadReferencedSha256Set(CatalogDb);
    finally
      CatalogDb.Free;
    end;
    ThumbHashes := Repo.LoadAllSha256Set;
    try
      for Hash in ThumbHashes.Keys do
        if not RefHashes.TryGetValue(Hash, Dummy) then
        begin
          SetLength(UnrefHashes, Length(UnrefHashes) + 1);
          UnrefHashes[High(UnrefHashes)] := Hash;
        end;
    finally
      ThumbHashes.Free;
      RefHashes.Free;
    end;
  end;

  Orphans := nil;
  KnownRelPaths := Repo.LoadAllExternalRelPaths;
  try
    if DirectoryExists(Ctx.DataDir) then
      CollectOrphanFiles(Ctx.DataDir, '', KnownRelPaths, Orphans);
  finally
    KnownRelPaths.Free;
  end;

  if (Length(UnrefHashes) = 0) and (Length(Orphans) = 0) then
  begin
    WriteLn('Nothing to prune.');
    Exit(0);
  end;

  if DryRun then
  begin
    WriteLn(Format(
      'Dry run: %d unreferenced hash(es) to prune, %d orphan file(s) in %s.',
      [Length(UnrefHashes), Length(Orphans), Ctx.DataDir]
    ));
    Exit(0);
  end;

  if (Length(UnrefHashes) > 0) and (not PromptAndWriteBackup(Ctx.DbCtx, NoBackup)) then
    Exit(1);

  DelRes := Default(TThumbDeleteResult);
  ExtSum := Default(TExternalRemoveSummary);
  if Length(UnrefHashes) > 0 then
  begin
    DelRes := Repo.DeleteBySha256List(UnrefHashes);
    ExtSum := RemoveExternalRelPaths(Ctx.DataDir, DelRes.ExternalRelPaths);
  end;

  OrphSum := RemoveExternalRelPaths(Ctx.DataDir, Orphans);
  if DoVacuum and (not OrphansOnly) then
    Ctx.DbCtx.Db.Exec('VACUUM;');

  WriteLn(Format(
    'Pruned %d row(s), %d external file(s), %d orphan file(s) (%s freed), %d empty dir(s).',
    [
      DelRes.RemovedRows,
      ExtSum.RemovedFiles,
      OrphSum.RemovedFiles,
      FormatSizeHuman(ExtSum.FreedBytes + OrphSum.FreedBytes),
      ExtSum.RemovedDirs + OrphSum.RemovedDirs
    ]
  ));
  Result := 0;
end;

end.
