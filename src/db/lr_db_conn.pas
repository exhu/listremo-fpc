unit lr_db_conn;

{$mode objfpc}{$H+}

interface

uses
  lr_sqlite;

type
  TDbOpenResult = record
    Db: TSqliteDatabase;
    DbSchemaVersion: Integer;
    IsReadOnly: Boolean;
  end;

function OpenRawConnection(
  const DbPath: string;
  BusyTimeoutMs: Cardinal = 60000
): TSqliteDatabase;
function OpenReadOnlyDatabase(
  const DbPath: string;
  BusyTimeoutMs: Cardinal = 60000
): TSqliteDatabase;
function OpenWorkerDatabase(
  const DbPath: string;
  BusyTimeoutMs: Cardinal = 60000
): TSqliteDatabase;
function OpenDatabaseChecked(
  const DbPath: string;
  BusyTimeoutMs: Cardinal = 60000
): TDbOpenResult;
function OpenDatabase(
  const DbPath: string;
  BusyTimeoutMs: Cardinal = 60000
): TSqliteDatabase;
function ReadDbSchemaVersion(Db: TSqliteDatabase): Integer;
function HasExistingTables(Db: TSqliteDatabase): Boolean;

implementation

uses
  SysUtils, lr_version, lr_os, lr_config, lr_db_schema, lr_db_migration;

function OpenRawConnection(
  const DbPath: string;
  BusyTimeoutMs: Cardinal
): TSqliteDatabase;
begin
  Assert(DbPath <> '', 'DbPath cannot be empty');
  Result := TSqliteDatabase.Create(DbPath, False);
  try
    Result.Exec('PRAGMA foreign_keys = ON;');
    Result.Exec(Format('PRAGMA busy_timeout = %d;', [BusyTimeoutMs]));
  except
    Result.Free;
    raise;
  end;
end;

function OpenReadOnlyDatabase(
  const DbPath: string;
  BusyTimeoutMs: Cardinal
): TSqliteDatabase;
begin
  Result := OpenRawConnection(DbPath, BusyTimeoutMs);
  try
    Result.Exec('PRAGMA query_only = ON;');
  except
    Result.Free;
    raise;
  end;
end;

function OpenWorkerDatabase(
  const DbPath: string;
  BusyTimeoutMs: Cardinal
): TSqliteDatabase;
begin
  Result := OpenRawConnection(DbPath, BusyTimeoutMs);
  try
    Result.Exec('PRAGMA synchronous = NORMAL;');
  except
    Result.Free;
    raise;
  end;
end;

function HasExistingTables(Db: TSqliteDatabase): Boolean;
var
  Stmt: TSqliteStatement;
begin
  Stmt := Db.Prepare(
    'SELECT 1 FROM sqlite_master ' +
    'WHERE type = ''table'' AND name NOT LIKE ''sqlite_%'' LIMIT 1;'
  );
  try
    Result := Stmt.Step;
  finally
    Stmt.Free;
  end;
end;

function ReadDbSchemaVersion(Db: TSqliteDatabase): Integer;
var
  Stmt: TSqliteStatement;
begin
  if not TableExists(Db, 'version') then
    Exit(0);
  Stmt := Db.Prepare(
    'SELECT schema_version FROM version ORDER BY id DESC LIMIT 1;'
  );
  try
    if not Stmt.Step then
      Exit(0);
    Result := Stmt.ColumnInt(0);
  finally
    Stmt.Free;
  end;
end;

procedure InitSchema(Db: TSqliteDatabase);
var
  NowTs: Int64;
  Row: TVersionRow;
begin
  CreateCoreTablesV1(Db);
  CreateSyncLocksTable(Db);
  AddFreeSpaceColumn(Db);
  CreateRootIgnoresTable(Db);
  if ReadDbSchemaVersion(Db) = 0 then
  begin
    NowTs := UtcUnixNow;
    Row.TargetVersion := SchemaVersion;
    Row.CreationDate := NowTs;
    Row.ModificationDate := NowTs;
    InsertVersionRow(Db, Row);
  end;
end;

function OpenDatabaseChecked(
  const DbPath: string;
  BusyTimeoutMs: Cardinal
): TDbOpenResult;
var
  Db: TSqliteDatabase;
  DbVer: Integer;
begin
  Assert(DbPath <> '', 'DbPath cannot be empty');
  EnsureDbDirectory(DbPath);

  Db := OpenRawConnection(DbPath, BusyTimeoutMs);
  try
    if not HasExistingTables(Db) then
    begin
      ApplyWritePragmas(Db);
      InitSchema(Db);
      Result.Db := Db;
      Result.DbSchemaVersion := SchemaVersion;
      Result.IsReadOnly := False;
      Exit;
    end;

    DbVer := ReadDbSchemaVersion(Db);
    if DbVer <> SchemaVersion then
    begin
      Db.Exec('PRAGMA query_only = ON;');
      Result.Db := Db;
      Result.DbSchemaVersion := DbVer;
      Result.IsReadOnly := True;
      Exit;
    end;

    ApplyWritePragmas(Db);
    Result.Db := Db;
    Result.DbSchemaVersion := DbVer;
    Result.IsReadOnly := False;
  except
    Db.Free;
    raise;
  end;
end;

function OpenDatabase(
  const DbPath: string;
  BusyTimeoutMs: Cardinal
): TSqliteDatabase;
begin
  Result := OpenDatabaseChecked(DbPath, BusyTimeoutMs).Db;
end;

end.
