unit lr_cmd_root;

{$mode objfpc}{$H+}

interface

uses
  lr_model, lr_cli_context;

function HandleRootCommand(
  var Ctx: TAppContext;
  const Args: TStringArray
): Integer;

implementation

uses
  SysUtils, lr_version, lr_db_repo, lr_out_options, lr_out_formatter;

function HandleRootCommand(
  var Ctx: TAppContext;
  const Args: TStringArray
): Integer;
var
  SubCmd, Name, Path, Pat: string;
  Repo: TRootRepository;
  Summaries: TRootSummaryArray;
begin
  if Length(Args) = 0 then
  begin
    WriteLn(StdErr, 'Error: Missing root subcommand (add, remove, set-path, list).');
    Exit(1);
  end;

  SubCmd := Args[0];
  Repo := TRootRepository.Create(Ctx.DbCtx.Db);

  if SubCmd = 'add' then
  begin
    if not RequireWritable(Ctx.DbCtx, SchemaVersion) then
      Exit(1);
    if Length(Args) < 3 then
    begin
      WriteLn(StdErr, 'Usage: listremo root add <name> <path>');
      Exit(1);
    end;
    Name := Args[1];
    Path := Args[2];
    Repo.AddRoot(Name, Path);
    PrintInfo(Ctx.OutOpts, Format('Added root ''%s'' -> %s', [Name, Path]));
    Exit(0);
  end;

  if SubCmd = 'remove' then
  begin
    if not RequireWritable(Ctx.DbCtx, SchemaVersion) then
      Exit(1);
    if Length(Args) < 2 then
    begin
      WriteLn(StdErr, 'Usage: listremo root remove <name>');
      Exit(1);
    end;
    Name := Args[1];
    if not Repo.RemoveRoot(Name) then
    begin
      WriteLn(StdErr, Format('Error: Root ''%s'' not found.', [Name]));
      Exit(1);
    end;
    PrintInfo(Ctx.OutOpts, Format('Removed root ''%s''.', [Name]));
    Exit(0);
  end;

  if SubCmd = 'set-path' then
  begin
    if not RequireWritable(Ctx.DbCtx, SchemaVersion) then
      Exit(1);
    if Length(Args) < 3 then
    begin
      WriteLn(StdErr, 'Usage: listremo root set-path <name> <path>');
      Exit(1);
    end;
    Name := Args[1];
    Path := Args[2];
    if not Repo.SetPath(Name, Path) then
    begin
      WriteLn(StdErr, Format('Error: Root ''%s'' not found.', [Name]));
      Exit(1);
    end;
    PrintInfo(Ctx.OutOpts, Format(
      'Updated path for root ''%s'' -> %s', [Name, Path]
    ));
    Exit(0);
  end;

  if SubCmd = 'list' then
  begin
    if Length(Args) >= 2 then
      Pat := Args[1]
    else
      Pat := '';
    Summaries := Repo.ListRootSummaries(Pat, False);
    if not FormatRoots(Summaries, Ctx.OutOpts) then
      Exit(1);
    Exit(0);
  end;

  WriteLn(StdErr, Format('Error: Unknown root subcommand ''%s''.', [SubCmd]));
  Result := 1;
end;

end.
