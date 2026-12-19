unit lr_cmd_migrate;

{$mode objfpc}{$H+}

interface

uses
  lr_model, lr_cli_context;

function HandleMigrateCommand(
  var Ctx: TAppContext;
  const Args: TStringArray
): Integer;

implementation

uses
  SysUtils, lr_version, lr_args, lr_db_migration;

function HandleMigrateCommand(
  var Ctx: TAppContext;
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

  if Ctx.DbCtx.DbSchemaVersion = SchemaVersion then
  begin
    WriteLn(Format('Database is already at schema version %d.', [SchemaVersion]));
    Exit(0);
  end;
  if Ctx.DbCtx.DbSchemaVersion > SchemaVersion then
  begin
    WriteLn(StdErr, Format(
      'Error: Database schema version (%d) is newer than supported (%d).',
      [Ctx.DbCtx.DbSchemaVersion, SchemaVersion]
    ));
    Exit(1);
  end;

  if not PromptAndWriteBackup(Ctx.DbCtx, NoBackup) then
    Exit(1);

  MigrateDatabase(Ctx.DbCtx.Db, Ctx.DbCtx.DbSchemaVersion);
  Ctx.DbCtx.DbSchemaVersion := SchemaVersion;
  Ctx.DbCtx.IsReadOnly := False;
  WriteLn(Format('Database migrated to schema version %d.', [SchemaVersion]));
  Result := 0;
end;

end.
