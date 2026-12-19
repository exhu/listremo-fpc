unit lrt_cmd_migrate;

{$mode objfpc}{$H+}

interface

uses
  lr_model, lrt_cli_context;

function HandleThumbMigrateCommand(
  var Ctx: TThumbContext;
  const Args: TStringArray
): Integer;

implementation

uses
  SysUtils, lr_version, lr_args, lr_cli_context, lrt_db_migration;

function HandleThumbMigrateCommand(
  var Ctx: TThumbContext;
  const Args: TStringArray
): Integer;
var
  Cur: TArgCursor;
  NoBackup: Boolean;
begin
  NoBackup := False;
  Cur := TArgCursor.Create(Args);
  while not Cur.Empty do
  begin
    if Cur.MatchFlag('--no-backup') then
      NoBackup := True
    else
    begin
      WriteLn(StdErr, Format('Error: Unknown option ''%s'' for migrate.', [Cur.Front]));
      Exit(1);
    end;
  end;

  if Ctx.DbCtx.DbSchemaVersion = ThumbSchemaVersion then
  begin
    WriteLn(Format(
      'Thumbnail database is already at schema version %d.',
      [ThumbSchemaVersion]
    ));
    Exit(0);
  end;
  if Ctx.DbCtx.DbSchemaVersion > ThumbSchemaVersion then
  begin
    WriteLn(StdErr, Format(
      'Error: Thumbnail DB schema version (%d) is newer than supported (%d).',
      [Ctx.DbCtx.DbSchemaVersion, ThumbSchemaVersion]
    ));
    Exit(1);
  end;

  if not PromptAndWriteBackup(Ctx.DbCtx, NoBackup) then
    Exit(1);

  MigrateThumbsDatabase(Ctx.DbCtx.Db, Ctx.DbCtx.DbSchemaVersion);
  Ctx.DbCtx.DbSchemaVersion := ThumbSchemaVersion;
  Ctx.DbCtx.IsReadOnly := False;
  WriteLn(Format(
    'Thumbnail database migrated to schema version %d.',
    [ThumbSchemaVersion]
  ));
  Result := 0;
end;

end.
