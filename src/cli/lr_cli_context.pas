unit lr_cli_context;

{$mode objfpc}{$H+}

interface

uses
  lr_sqlite, lr_out_options;

type
  TDbContext = record
    Db: TSqliteDatabase;
    DbPath: string;
    DbSchemaVersion: Integer;
    IsReadOnly: Boolean;
    BusyTimeoutMs: Cardinal;
  end;

  TAppContext = record
    DbCtx: TDbContext;
    OutOpts: TOutputOptions;
  end;

function RequireWritable(
  const Ctx: TDbContext;
  ExpectedVersion: Integer;
  const MigrateCmd: string = 'listremo migrate'
): Boolean;
function PromptAndWriteBackup(
  const Ctx: TDbContext;
  NoBackup: Boolean
): Boolean;

implementation

uses
  SysUtils, lr_db_backup;

function RequireWritable(
  const Ctx: TDbContext;
  ExpectedVersion: Integer;
  const MigrateCmd: string
): Boolean;
begin
  if not Ctx.IsReadOnly then
    Exit(True);
  if Ctx.DbSchemaVersion < ExpectedVersion then
    WriteLn(StdErr, Format(
      'Error: Database schema version (%d) is older than required (%d). ' +
      'Run ''%s'' first.',
      [Ctx.DbSchemaVersion, ExpectedVersion, MigrateCmd]
    ))
  else
    WriteLn(StdErr, Format(
      'Error: Database schema version (%d) is newer than supported (%d). ' +
      'Upgrade the application before writing.',
      [Ctx.DbSchemaVersion, ExpectedVersion]
    ));
  Result := False;
end;

function PromptAndWriteBackup(
  const Ctx: TDbContext;
  NoBackup: Boolean
): Boolean;
var
  Proposed, Line, BackupPath: string;
begin
  if NoBackup or (Ctx.DbPath = ':memory:') then
    Exit(True);
  Proposed := ProposeBackupPath(Ctx.DbPath);
  Write(StdErr, Format(
    'Save database backup before modifying [%s] (enter "n" to skip): ',
    [Proposed]
  ));
  Flush(StdErr);
  if EOF(Input) then
    Line := ''
  else
    ReadLn(Input, Line);
  Line := Trim(Line);
  if (LowerCase(Line) = 'n') or (LowerCase(Line) = 'no') then
    Exit(True);
  if Line = '' then
    BackupPath := Proposed
  else
    BackupPath := Line;
  try
    WriteDatabaseBackup(Ctx.Db, BackupPath);
    WriteLn(StdErr, 'Backup saved to: ', BackupPath);
    Result := True;
  except
    on E: Exception do
    begin
      WriteLn(StdErr, 'Error: Failed to create backup: ', E.Message);
      Result := False;
    end;
  end;
end;

end.
