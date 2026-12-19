unit lr_cmd_import;

{$mode objfpc}{$H+}
{$modeswitch nestedprocvars}

interface

uses
  lr_model, lr_cli_context;

function HandleImportCommand(
  var Ctx: TAppContext;
  const Args: TStringArray
): Integer;

implementation

uses
  SysUtils, lr_version, lr_args, lr_pattern, lr_sqlite, lr_db_conn,
  lr_db_repo;

function HandleImportCommand(
  var Ctx: TAppContext;
  const Args: TStringArray
): Integer;
var
  Cur: TArgCursor;
  SrcDbPath: string;
  Patterns: TStringArray;
  PatCnt: SizeInt;
  NoBackup, NoUpdate: Boolean;
  SrcDb: TSqliteDatabase;
  SrcVer: Integer;
  SrcRootRepo, DstRootRepo: TRootRepository;
  SrcEntryRepo, DstEntryRepo: TEntryRepository;
  SrcRoots, Matched: TRootArray;
  I, J: SizeInt;
  SeenIds: array of Int64;
  FoundDup: Boolean;
  DstRoot: TRoot;
  TargetRootId: Int64;
  ImportedNew, UpdatedCount, SkippedCount: SizeUInt;
  Pat: TNamePattern;
  Ignores: TStringArray;

  procedure CopyBatch(const Batch: TEntryArray);
  begin
    DstEntryRepo.UpsertEntriesBatch(TargetRootId, Batch);
  end;

begin
  if not RequireWritable(Ctx.DbCtx, SchemaVersion) then
    Exit(1);

  SrcDbPath := '';
  Patterns := nil;
  PatCnt := 0;
  NoBackup := False;
  NoUpdate := False;

  Cur := TArgCursor.Create(Args);
  while not Cur.Empty do
  begin
    if Cur.MatchFlag('--no-backup') then
      NoBackup := True
    else if Cur.MatchFlag('--no-update') then
      NoUpdate := True
    else if Cur.IsOption then
    begin
      WriteLn(StdErr, Format('Error: Unknown option ''%s'' for import.', [Cur.Front]));
      Exit(1);
    end
    else if SrcDbPath = '' then
      SrcDbPath := Cur.Take
    else
    begin
      SetLength(Patterns, PatCnt + 1);
      Patterns[PatCnt] := Cur.Take;
      Inc(PatCnt);
    end;
  end;

  if SrcDbPath = '' then
  begin
    WriteLn(StdErr, 'Usage: listremo import <db_file> [<root_pattern>...] [--no-backup] [--no-update]');
    Exit(1);
  end;
  if not FileExists(SrcDbPath) then
  begin
    WriteLn(StdErr, Format('Error: Source database file not found: %s', [SrcDbPath]));
    Exit(1);
  end;

  SrcDb := OpenReadOnlyDatabase(SrcDbPath, Ctx.DbCtx.BusyTimeoutMs);
  try
    SrcVer := ReadDbSchemaVersion(SrcDb);
    if SrcVer <> SchemaVersion then
    begin
      WriteLn(StdErr, Format(
        'Error: Source database schema version (%d) does not match target (%d).',
        [SrcVer, SchemaVersion]
      ));
      Exit(1);
    end;

    SrcRootRepo := TRootRepository.Create(SrcDb);
    SrcEntryRepo := TEntryRepository.Create(SrcDb);
    DstRootRepo := TRootRepository.Create(Ctx.DbCtx.Db);
    DstEntryRepo := TEntryRepository.Create(Ctx.DbCtx.Db);

    SrcRoots := nil;
    SeenIds := nil;
    if PatCnt = 0 then
      SrcRoots := SrcRootRepo.ListRoots
    else
    begin
      for I := 0 to PatCnt - 1 do
      begin
        Pat.Text := Patterns[I];
        Pat.UseGlob := False;
        Matched := SrcRootRepo.FindByNamePattern(Pat);
        for J := 0 to High(Matched) do
        begin
          FoundDup := False;
          for TargetRootId in SeenIds do
            if TargetRootId = Matched[J].Id then
            begin
              FoundDup := True;
              Break;
            end;
          if not FoundDup then
          begin
            SetLength(SeenIds, Length(SeenIds) + 1);
            SeenIds[High(SeenIds)] := Matched[J].Id;
            SetLength(SrcRoots, Length(SrcRoots) + 1);
            SrcRoots[High(SrcRoots)] := Matched[J];
          end;
        end;
      end;
    end;

    if Length(SrcRoots) = 0 then
    begin
      WriteLn('No matching roots found to import.');
      Exit(0);
    end;

    if not PromptAndWriteBackup(Ctx.DbCtx, NoBackup) then
      Exit(1);

    ImportedNew := 0;
    UpdatedCount := 0;
    SkippedCount := 0;

    for I := 0 to High(SrcRoots) do
    begin
      if DstRootRepo.FindByName(SrcRoots[I].Name, DstRoot) then
      begin
        if NoUpdate or (not SrcRoots[I].HasLastSync) or
           (DstRoot.HasLastSync and (SrcRoots[I].LastSync <= DstRoot.LastSync)) then
        begin
          Inc(SkippedCount);
          Continue;
        end;
        TargetRootId := DstRoot.Id;
        DstEntryRepo.ClearRootEntries(TargetRootId);
        DstRootRepo.UpdateImportedRoot(TargetRootId, SrcRoots[I]);
        SrcEntryRepo.ForEachEntryBatchByRootId(SrcRoots[I].Id, 1000, @CopyBatch);
        Ignores := SrcRootRepo.ListIgnorePatterns(SrcRoots[I].Id);
        DstRootRepo.ClearIgnorePatterns(TargetRootId);
        DstRootRepo.AddIgnorePatterns(TargetRootId, Ignores);
        Inc(UpdatedCount);
      end
      else
      begin
        TargetRootId := DstRootRepo.InsertImportedRoot(SrcRoots[I]);
        SrcEntryRepo.ForEachEntryBatchByRootId(SrcRoots[I].Id, 1000, @CopyBatch);
        Ignores := SrcRootRepo.ListIgnorePatterns(SrcRoots[I].Id);
        DstRootRepo.AddIgnorePatterns(TargetRootId, Ignores);
        Inc(ImportedNew);
      end;
    end;

    WriteLn(Format(
      'Import complete: %d added, %d updated, %d skipped.',
      [ImportedNew, UpdatedCount, SkippedCount]
    ));
    Result := 0;
  finally
    SrcDb.Free;
  end;
end;

end.
