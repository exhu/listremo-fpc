unit lr_db_migration;

{$mode objfpc}{$H+}

interface

uses
  lr_sqlite;

type
  TVersionRow = record
    TargetVersion: Integer;
    CreationDate: Int64;
    ModificationDate: Int64;
  end;

procedure ApplyWritePragmas(Db: TSqliteDatabase);
procedure CreateCoreTablesV1(Db: TSqliteDatabase);
procedure CreateSyncLocksTable(Db: TSqliteDatabase);
procedure AddFreeSpaceColumn(Db: TSqliteDatabase);
procedure CreateRootIgnoresTable(Db: TSqliteDatabase);
procedure InsertVersionRow(Db: TSqliteDatabase; const Row: TVersionRow);
procedure MigrateDatabase(Db: TSqliteDatabase; FromVersion: Integer);

implementation

uses
  SysUtils, lr_version, lr_os, lr_db_schema;

procedure ApplyWritePragmas(Db: TSqliteDatabase);
begin
  Db.Exec('PRAGMA journal_mode = WAL;');
  Db.Exec('PRAGMA synchronous = NORMAL;');
end;

procedure CreateEntryIndexes(Db: TSqliteDatabase);
begin
  Db.Exec(
    'CREATE INDEX IF NOT EXISTS idx_entries_root_id ON entries(root_id);'
  );
  Db.Exec(
    'CREATE INDEX IF NOT EXISTS idx_entries_sha256 ON entries(sha256);'
  );
  Db.Exec(
    'CREATE INDEX IF NOT EXISTS idx_entries_root_sha256 ' +
    'ON entries(root_id, sha256);'
  );
  Db.Exec(
    'CREATE INDEX IF NOT EXISTS idx_entries_is_dir_sha256 ' +
    'ON entries(is_dir, sha256);'
  );
end;

procedure CreateCoreTablesV1(Db: TSqliteDatabase);
begin
  Db.Exec(
    'CREATE TABLE IF NOT EXISTS version (' +
    '  id                INTEGER PRIMARY KEY AUTOINCREMENT,' +
    '  schema_version    INTEGER NOT NULL,' +
    '  app_version       TEXT NOT NULL,' +
    '  creation_date     INTEGER NOT NULL,' +
    '  modification_date INTEGER NOT NULL' +
    ');'
  );

  Db.Exec(
    'CREATE TABLE IF NOT EXISTS roots (' +
    '  id          INTEGER PRIMARY KEY AUTOINCREMENT,' +
    '  name        TEXT NOT NULL UNIQUE,' +
    '  path        TEXT NOT NULL,' +
    '  created_at  INTEGER NOT NULL,' +
    '  last_sync   INTEGER' +
    ');'
  );

  Db.Exec(
    'CREATE TABLE IF NOT EXISTS entries (' +
    '  id          INTEGER PRIMARY KEY AUTOINCREMENT,' +
    '  root_id     INTEGER NOT NULL REFERENCES roots(id) ON DELETE CASCADE,' +
    '  rel_path    TEXT NOT NULL,' +
    '  parent_path TEXT,' +
    '  name        TEXT NOT NULL,' +
    '  is_dir      INTEGER NOT NULL,' +
    '  size        INTEGER NOT NULL,' +
    '  mtime       INTEGER NOT NULL,' +
    '  sha256      TEXT NOT NULL,' +
    '  UNIQUE(root_id, rel_path)' +
    ');'
  );

  CreateEntryIndexes(Db);
end;

procedure CreateSyncLocksTable(Db: TSqliteDatabase);
begin
  Db.Exec(
    'CREATE TABLE IF NOT EXISTS sync_locks (' +
    '  root_id     INTEGER PRIMARY KEY REFERENCES roots(id) ON DELETE CASCADE,' +
    '  pid         INTEGER NOT NULL,' +
    '  started_at  INTEGER NOT NULL,' +
    '  hostname    TEXT NOT NULL' +
    ');'
  );
end;

procedure AddFreeSpaceColumn(Db: TSqliteDatabase);
begin
  Db.Exec('ALTER TABLE roots ADD COLUMN free_space INTEGER;');
end;

procedure CreateRootIgnoresTable(Db: TSqliteDatabase);
begin
  Db.Exec(
    'CREATE TABLE IF NOT EXISTS root_ignores (' +
    '  id       INTEGER PRIMARY KEY AUTOINCREMENT,' +
    '  root_id  INTEGER NOT NULL REFERENCES roots(id) ON DELETE CASCADE,' +
    '  pattern  TEXT NOT NULL,' +
    '  UNIQUE(root_id, pattern)' +
    ');'
  );
  Db.Exec(
    'CREATE INDEX IF NOT EXISTS idx_root_ignores_root_id ' +
    'ON root_ignores(root_id);'
  );
end;

procedure InsertVersionRow(Db: TSqliteDatabase; const Row: TVersionRow);
var
  Stmt: TSqliteStatement;
begin
  Stmt := Db.Prepare(
    'INSERT INTO version (' +
    '  schema_version, app_version, creation_date, modification_date' +
    ') VALUES (?, ?, ?, ?);'
  );
  try
    Stmt.BindInt64(1, Row.TargetVersion);
    Stmt.BindText(2, AppVersion);
    Stmt.BindInt64(3, Row.CreationDate);
    Stmt.BindInt64(4, Row.ModificationDate);
    Stmt.Exec;
  finally
    Stmt.Free;
  end;
end;

function ResolveDbCreationDate(
  Db: TSqliteDatabase;
  FallbackNow: Int64
): Int64;
var
  Stmt: TSqliteStatement;
begin
  if TableExists(Db, 'version') then
  begin
    Stmt := Db.Prepare(
      'SELECT creation_date FROM version ORDER BY id ASC LIMIT 1;'
    );
    try
      if Stmt.Step then
        Exit(Stmt.ColumnInt64(0));
    finally
      Stmt.Free;
    end;
  end;

  if TableExists(Db, 'roots') then
  begin
    Stmt := Db.Prepare('SELECT MIN(created_at) FROM roots;');
    try
      if Stmt.Step and (not Stmt.ColumnIsNull(0)) then
        Exit(Stmt.ColumnInt64(0));
    finally
      Stmt.Free;
    end;
  end;

  Result := FallbackNow;
end;

procedure RunMigrationSteps(Db: TSqliteDatabase; FromVersion: Integer);
var
  NowTs, CreationDate: Int64;
  V: Integer;
  Row: TVersionRow;
begin
  NowTs := UtcUnixNow;
  CreationDate := ResolveDbCreationDate(Db, NowTs);

  for V := FromVersion to SchemaVersion - 1 do
  begin
    Row.TargetVersion := V + 1;
    Row.CreationDate := CreationDate;
    Row.ModificationDate := NowTs;
    case V of
      0:
        begin
          CreateCoreTablesV1(Db);
          InsertVersionRow(Db, Row);
        end;
      1:
        begin
          CreateSyncLocksTable(Db);
          InsertVersionRow(Db, Row);
        end;
      2:
        begin
          AddFreeSpaceColumn(Db);
          InsertVersionRow(Db, Row);
        end;
      3:
        begin
          CreateRootIgnoresTable(Db);
          InsertVersionRow(Db, Row);
        end;
    else
      raise Exception.CreateFmt(
        'Unhandled migration step from version %d', [V]
      );
    end;
  end;
end;

procedure MigrateDatabase(Db: TSqliteDatabase; FromVersion: Integer);
var
  WasQueryOnly: Boolean;
begin
  if (FromVersion < 0) or (FromVersion >= SchemaVersion) then
    raise Exception.CreateFmt(
      'Unsupported schema migration from version %d to %d',
      [FromVersion, SchemaVersion]
    );

  WasQueryOnly := Db.OneInt64('PRAGMA query_only;') <> 0;
  if WasQueryOnly then
    Db.Exec('PRAGMA query_only = OFF;');
  try
    Db.BeginTransaction;
    try
      RunMigrationSteps(Db, FromVersion);
      Db.CommitTransaction;
    except
      Db.RollbackTransaction;
      if WasQueryOnly then
        Db.Exec('PRAGMA query_only = ON;');
      raise;
    end;
  except
    raise;
  end;
  ApplyWritePragmas(Db);
end;

end.
