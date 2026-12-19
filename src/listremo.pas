program listremo;

{$mode objfpc}{$H+}

uses
  {$IFDEF UNIX}cthreads,{$ENDIF}
  SysUtils,
  lr_version, lr_os, lr_config, lr_model, lr_args,
  lr_db_conn, lr_out_options, lr_out_console, lrt_model,
  lr_cli_context, lr_cli_usage, lr_cmd_root, lr_cmd_ignore,
  lr_cmd_sync, lr_cmd_query, lr_cmd_import, lr_cmd_migrate;

function RunApp(const RawArgs: TStringArray): Integer;
var
  Cur: TArgCursor;
  DbPathCli, ThumbsDbCli, ThumbsDirCli, Val, Cmd: string;
  OutOpts: TOutputOptions;
  ColorMode: TColorMode;
  BusyTimeoutMs: Cardinal;
  N: Int64;
  CmdArgs: TStringArray;
  CmdArgCnt: SizeInt;
  OpenRes: TDbOpenResult;
  Ctx: TAppContext;
begin
  DbPathCli := '';
  ThumbsDbCli := '';
  ThumbsDirCli := '';
  OutOpts := DefaultOutputOptions;
  ColorMode := cmAuto;
  BusyTimeoutMs := 60000;

  Cur := TArgCursor.Create(RawArgs);
  while (not Cur.Empty) and Cur.IsOption do
  begin
    if Cur.MatchFlag('-h', '--help') then
    begin
      PrintUsage;
      Exit(0);
    end
    else if Cur.MatchFlag('--version') then
    begin
      WriteLn('listremo ', AppVersion);
      Exit(0);
    end
    else if Cur.MatchFlag('--db') then
    begin
      if not Cur.NextValue('--db', DbPathCli) then
        Exit(1);
    end
    else if Cur.MatchFlag('--format') then
    begin
      if not Cur.NextValue('--format', Val) then
        Exit(1);
      if not ParseOutputFormat(Val, OutOpts.Format) then
      begin
        WriteLn(StdErr, Format(
          'Invalid format ''%s''. Valid values: console, csv, html.', [Val]
        ));
        Exit(1);
      end;
    end
    else if Cur.MatchFlag('--csv') then
      OutOpts.Format := ofCsv
    else if Cur.MatchFlag('--html') then
      OutOpts.Format := ofHtml
    else if Cur.MatchFlag('-o', '--output') then
    begin
      if not Cur.NextValue('--output', OutOpts.OutputPath) then
        Exit(1);
    end
    else if Cur.MatchFlag('--thumbs-db') then
    begin
      if not Cur.NextValue('--thumbs-db', ThumbsDbCli) then
        Exit(1);
    end
    else if Cur.MatchFlag('--thumbs-data-dir') then
    begin
      if not Cur.NextValue('--thumbs-data-dir', ThumbsDirCli) then
        Exit(1);
    end
    else if Cur.MatchFlag('--thumb-size') then
    begin
      if not Cur.NextValue('--thumb-size', Val) then
        Exit(1);
      if not ParseThumbSize(Val, OutOpts.Thumbs.Size) then
      begin
        WriteLn(StdErr, Format('Invalid --thumb-size value ''%s''.', [Val]));
        Exit(1);
      end;
      OutOpts.Thumbs.HasSize := True;
    end
    else if Cur.MatchFlag('--thumb-format') then
    begin
      if not Cur.NextValue('--thumb-format', Val) then
        Exit(1);
      if not ParseThumbFormat(Val, OutOpts.Thumbs.Format) then
      begin
        WriteLn(StdErr, Format(
          'Invalid --thumb-format value ''%s''. Valid values: webp, jpeg, png, jxl.',
          [Val]
        ));
        Exit(1);
      end;
      OutOpts.Thumbs.HasFormat := True;
    end
    else if Cur.MatchFlag('--color') then
    begin
      if not Cur.NextValue('--color', Val) then
        Exit(1);
      if not ParseColorMode(Val, ColorMode) then
      begin
        WriteLn(StdErr, Format(
          'Invalid color ''%s''. Valid values: auto, always, never.', [Val]
        ));
        Exit(1);
      end;
    end
    else if Cur.MatchFlag('--full-hash') then
      OutOpts.FullHash := True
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
    PrintUsage;
    Exit(0);
  end;

  Cmd := Cur.Take;
  if Cmd = 'help' then
  begin
    PrintUsage;
    Exit(0);
  end;

  if ThumbsDbCli <> '' then
  begin
    if (OutOpts.Format <> ofHtml) or (OutOpts.OutputPath = '') then
    begin
      WriteLn(StdErr, 'Error: --thumbs-db requires --html and -o/--output.');
      Exit(1);
    end;
    OutOpts.Thumbs.ThumbsDbPath := ThumbsDbCli;
    OutOpts.Thumbs.DataDir := ResolveThumbsDataDir(ThumbsDbCli, ThumbsDirCli);
    OutOpts.Thumbs.BusyTimeoutMs := BusyTimeoutMs;
  end;

  OutOpts.Styler.Enabled := (OutOpts.OutputPath = '') and
    ResolveColorEnabled(ColorMode, IsStdoutTty);

  CmdArgs := nil;
  CmdArgCnt := 0;
  while not Cur.Empty do
  begin
    SetLength(CmdArgs, CmdArgCnt + 1);
    CmdArgs[CmdArgCnt] := Cur.Take;
    Inc(CmdArgCnt);
  end;

  Ctx := Default(TAppContext);
  Ctx.OutOpts := OutOpts;
  Ctx.DbCtx.DbPath := ResolveDbPath(DbPathCli);
  Ctx.DbCtx.BusyTimeoutMs := BusyTimeoutMs;

  OpenRes := OpenDatabaseChecked(Ctx.DbCtx.DbPath, BusyTimeoutMs);
  Ctx.DbCtx.Db := OpenRes.Db;
  Ctx.DbCtx.DbSchemaVersion := OpenRes.DbSchemaVersion;
  Ctx.DbCtx.IsReadOnly := OpenRes.IsReadOnly;
  try
    if Cmd = 'root' then
      Result := HandleRootCommand(Ctx, CmdArgs)
    else if Cmd = 'ignore' then
      Result := HandleIgnoreCommand(Ctx, CmdArgs)
    else if Cmd = 'ignore-delete' then
      Result := HandleIgnoreDeleteCommand(Ctx, CmdArgs)
    else if Cmd = 'sync' then
      Result := HandleSyncCommand(Ctx, CmdArgs)
    else if (Cmd = 'list') or (Cmd = 'files') then
      Result := HandleListCommand(Ctx, CmdArgs)
    else if Cmd = 'duplicates' then
      Result := HandleDuplicatesCommand(Ctx, CmdArgs)
    else if Cmd = 'unique' then
      Result := HandleUniqueCommand(Ctx, CmdArgs)
    else if Cmd = 'import' then
      Result := HandleImportCommand(Ctx, CmdArgs)
    else if Cmd = 'migrate' then
      Result := HandleMigrateCommand(Ctx, CmdArgs)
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
    ExitCode := RunApp(CollectCliArgs);
  except
    on E: Exception do
    begin
      WriteLn(StdErr, 'Error: ', E.Message);
      ExitCode := 1;
    end;
  end;
end.
