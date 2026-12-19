program listremo_thumb;

{$mode objfpc}{$H+}

uses
  {$IFDEF UNIX}cthreads,{$ENDIF}
  SysUtils,
  lr_version, lr_config, lr_model, lr_args, lr_db_conn,
  lrt_db_conn, lrt_cli_context, lrt_cli_usage,
  lrt_cmd_generate, lrt_cmd_delete, lrt_cmd_prune,
  lrt_cmd_status, lrt_cmd_export, lrt_cmd_migrate;

function RunThumbApp(const RawArgs: TStringArray): Integer;
var
  Cur: TArgCursor;
  CatalogDbCli, ThumbsDbCli, DataDirCli, Val, Cmd: string;
  BusyTimeoutMs: Cardinal;
  N: Int64;
  CmdArgs: TStringArray;
  CmdArgCnt: SizeInt;
  OpenRes: TDbOpenResult;
  Ctx: TThumbContext;
begin
  CatalogDbCli := '';
  ThumbsDbCli := '';
  DataDirCli := '';
  BusyTimeoutMs := 60000;

  Cur := TArgCursor.Create(RawArgs);
  while (not Cur.Empty) and Cur.IsOption do
  begin
    if Cur.MatchFlag('-h', '--help') then
    begin
      PrintThumbUsage;
      Exit(0);
    end
    else if Cur.MatchFlag('--version') then
    begin
      WriteLn('listremo-thumb ', AppVersion);
      Exit(0);
    end
    else if Cur.MatchFlag('--db') then
    begin
      if not Cur.NextValue('--db', CatalogDbCli) then
        Exit(1);
    end
    else if Cur.MatchFlag('--thumbs-db') then
    begin
      if not Cur.NextValue('--thumbs-db', ThumbsDbCli) then
        Exit(1);
    end
    else if Cur.MatchFlag('--data-dir') then
    begin
      if not Cur.NextValue('--data-dir', DataDirCli) then
        Exit(1);
    end
    else if Cur.MatchFlag('--busy-timeout') then
    begin
      if not Cur.NextValue('--busy-timeout', Val) then
        Exit(1);
      if (not TryStrToInt64(Val, N)) or (N < 0) then
      begin
        WriteLn(StdErr, Format('Error: Invalid --busy-timeout ''%s''.', [Val]));
        Exit(1);
      end;
      BusyTimeoutMs := Cardinal(N);
    end
    else
    begin
      WriteLn(StdErr, Format('Error: Unknown global option ''%s''.', [Cur.Front]));
      Exit(1);
    end;
  end;

  if Cur.Empty then
  begin
    PrintThumbUsage;
    Exit(0);
  end;

  Cmd := Cur.Take;
  if Cmd = 'help' then
  begin
    PrintThumbUsage;
    Exit(0);
  end;

  CmdArgs := nil;
  CmdArgCnt := 0;
  while not Cur.Empty do
  begin
    SetLength(CmdArgs, CmdArgCnt + 1);
    CmdArgs[CmdArgCnt] := Cur.Take;
    Inc(CmdArgCnt);
  end;

  Ctx := Default(TThumbContext);
  Ctx.CatalogDbPath := ResolveDbPath(CatalogDbCli);
  Ctx.DbCtx.DbPath := ResolveThumbsDbPath(ThumbsDbCli);
  Ctx.DataDir := ResolveThumbsDataDir(Ctx.DbCtx.DbPath, DataDirCli);
  Ctx.DbCtx.BusyTimeoutMs := BusyTimeoutMs;

  OpenRes := OpenThumbsDatabaseChecked(Ctx.DbCtx.DbPath, BusyTimeoutMs);
  Ctx.DbCtx.Db := OpenRes.Db;
  Ctx.DbCtx.DbSchemaVersion := OpenRes.DbSchemaVersion;
  Ctx.DbCtx.IsReadOnly := OpenRes.IsReadOnly;
  try
    if Cmd = 'generate' then
      Result := HandleThumbGenerateCommand(Ctx, CmdArgs)
    else if Cmd = 'delete' then
      Result := HandleThumbDeleteCommand(Ctx, CmdArgs)
    else if Cmd = 'prune' then
      Result := HandleThumbPruneCommand(Ctx, CmdArgs)
    else if Cmd = 'status' then
      Result := HandleThumbStatusCommand(Ctx, CmdArgs)
    else if Cmd = 'export' then
      Result := HandleThumbExportCommand(Ctx, CmdArgs)
    else if Cmd = 'migrate' then
      Result := HandleThumbMigrateCommand(Ctx, CmdArgs)
    else
    begin
      WriteLn(StdErr, Format('Error: Unknown command ''%s''.', [Cmd]));
      Result := 1;
    end;
  finally
    Ctx.DbCtx.Db.Free;
  end;
end;

begin
  try
    ExitCode := RunThumbApp(CollectCliArgs);
  except
    on E: Exception do
    begin
      WriteLn(StdErr, 'Error: ', E.Message);
      ExitCode := 1;
    end;
  end;
end.
