unit lrt_cmd_delete;

{$mode objfpc}{$H+}

interface

uses
  lr_model, lrt_cli_context;

function HandleThumbDeleteCommand(
  var Ctx: TThumbContext;
  const Args: TStringArray
): Integer;

implementation

uses
  SysUtils, lr_args, lr_cli_context, lr_out_units,
  lrt_model, lrt_storage, lrt_db_repo;

procedure AppendSizes(var Dest: TCardinalArray; const Extra: TCardinalArray);
var
  I, J: SizeInt;
  Dup: Boolean;
begin
  for I := 0 to High(Extra) do
  begin
    Dup := False;
    for J := 0 to High(Dest) do
      if Dest[J] = Extra[I] then
      begin
        Dup := True;
        Break;
      end;
    if not Dup then
    begin
      SetLength(Dest, Length(Dest) + 1);
      Dest[High(Dest)] := Extra[I];
    end;
  end;
end;

procedure AppendFormat(var Dest: TThumbFormatArray; Fmt: TThumbFormat);
var
  J: SizeInt;
begin
  for J := 0 to High(Dest) do
    if Dest[J] = Fmt then
      Exit;
  SetLength(Dest, Length(Dest) + 1);
  Dest[High(Dest)] := Fmt;
end;

function HandleThumbDeleteCommand(
  var Ctx: TThumbContext;
  const Args: TStringArray
): Integer;
var
  Cur: TArgCursor;
  Filter: TThumbDeleteFilter;
  AllFlag, DryRun, DoVacuum, NoBackup: Boolean;
  Val, ErrMsg: string;
  ParsedSizes: TCardinalArray;
  Parts: TStringArray;
  Fmt: TThumbFormat;
  I: SizeInt;
  Repo: TThumbRepository;
  Plan: TThumbDeletePlan;
  DelRes: TThumbDeleteResult;
  ExtSum: TExternalRemoveSummary;
begin
  Filter := Default(TThumbDeleteFilter);
  Filter.Storage := sfAll;
  AllFlag := False;
  DryRun := False;
  DoVacuum := False;
  NoBackup := False;

  Cur := TArgCursor.Create(Args);
  while not Cur.Empty do
  begin
    if Cur.MatchFlag('--all') then
      AllFlag := True
    else if Cur.MatchFlag('--dry-run') then
      DryRun := True
    else if Cur.MatchFlag('--vacuum') then
      DoVacuum := True
    else if Cur.MatchFlag('--no-backup') then
      NoBackup := True
    else if Cur.MatchFlag('--size', '--sizes') then
    begin
      if not Cur.NextValue('--sizes', Val) then
        Exit(1);
      if not ParseSizesList(Val, ParsedSizes, ErrMsg) then
      begin
        WriteLn(StdErr, 'Error: ', ErrMsg);
        Exit(1);
      end;
      AppendSizes(Filter.Sizes, ParsedSizes);
    end
    else if Cur.MatchFlag('--format', '--formats') then
    begin
      if not Cur.NextValue('--formats', Val) then
        Exit(1);
      Parts := Val.Split([',']);
      for I := 0 to High(Parts) do
      begin
        if Trim(Parts[I]) = '' then
          Continue;
        if not ParseThumbFormat(Parts[I], Fmt) then
        begin
          WriteLn(StdErr, Format('Error: Invalid format ''%s''.', [Trim(Parts[I])]));
          Exit(1);
        end;
        AppendFormat(Filter.Formats, Fmt);
      end;
    end
    else if Cur.MatchFlag('--storage') then
    begin
      if not Cur.NextValue('--storage', Val) then
        Exit(1);
      if not ParseStorageFilter(Val, Filter.Storage) then
      begin
        WriteLn(StdErr, Format('Error: Invalid --storage ''%s''.', [Val]));
        Exit(1);
      end;
    end
    else
    begin
      WriteLn(StdErr, Format('Error: Unknown option ''%s'' for delete.', [Cur.Front]));
      Exit(1);
    end;
  end;

  if (Length(Filter.Sizes) = 0) and (Length(Filter.Formats) = 0) and
     (not AllFlag) then
  begin
    WriteLn(StdErr, 'Error: Specify --sizes, --formats, or --all to delete thumbnails.');
    Exit(1);
  end;

  if (not DryRun) and (not RequireThumbsWritable(Ctx.DbCtx)) then
    Exit(1);

  Repo := TThumbRepository.Create(Ctx.DbCtx.Db);
  Plan := Repo.PlanDelete(Filter);
  if Plan.TotalCount = 0 then
  begin
    WriteLn('No matching thumbnails found.');
    Exit(0);
  end;

  if DryRun then
  begin
    WriteLn(Format(
      'Dry run: would delete %d thumbnail(s) (%d inline / %s, %d external / %s).',
      [
        Plan.TotalCount,
        Plan.DbCount, FormatSizeHuman(Plan.DbBytes),
        Plan.DirCount, FormatSizeHuman(Plan.DirBytes)
      ]
    ));
    Exit(0);
  end;

  if not PromptAndWriteBackup(Ctx.DbCtx, NoBackup) then
    Exit(1);

  DelRes := Repo.DeleteMatching(Filter);
  ExtSum := RemoveExternalRelPaths(Ctx.DataDir, DelRes.ExternalRelPaths);
  if DoVacuum then
    Ctx.DbCtx.Db.Exec('VACUUM;');

  WriteLn(Format(
    'Deleted %d thumbnail row(s), %d external file(s) (%s freed), %d empty dir(s).',
    [
      DelRes.RemovedRows,
      ExtSum.RemovedFiles,
      FormatSizeHuman(ExtSum.FreedBytes),
      ExtSum.RemovedDirs
    ]
  ));
  Result := 0;
end;

end.
