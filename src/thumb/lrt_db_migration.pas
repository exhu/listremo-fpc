unit lrt_db_migration;

{$mode objfpc}{$H+}

interface

uses
  lr_sqlite;

type
  TThumbVersionRow = record
    TargetVersion: Integer;
    CreationDate: Int64;
    ModificationDate: Int64;
  end;

procedure CreateThumbTablesV1(Db: TSqliteDatabase);
procedure InsertThumbVersionRow(
  Db: TSqliteDatabase;
  const Row: TThumbVersionRow
);
procedure MigrateThumbsDatabase(Db: TSqliteDatabase; FromVersion: Integer);

implementation

uses
  SysUtils, lr_version, lr_os, lr_db_schema, lr_db_migration;

procedure CreateThumbTablesV1(Db: TSqliteDatabase);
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
    'CREATE TABLE IF NOT EXISTS thumbnails (' +
    '  sha256       TEXT NOT NULL,' +
    '  max_size     INTEGER NOT NULL,' +
    '  format       TEXT NOT NULL,' +
    '  width        INTEGER NOT NULL,' +
    '  height       INTEGER NOT NULL,' +
    '  byte_size    INTEGER NOT NULL,' +
    '  quality      INTEGER NOT NULL,' +
    '  storage_kind TEXT NOT NULL CHECK (storage_kind IN (''db'', ''dir'')),' +
    '  rel_path     TEXT,' +
    '  data         BLOB,' +
    '  created_at   INTEGER NOT NULL,' +
    '  PRIMARY KEY (sha256, max_size, format),' +
    '  CHECK (' +
    '    (storage_kind = ''db''  AND data IS NOT NULL AND rel_path IS NULL) OR' +
    '    (storage_kind = ''dir'' AND rel_path IS NOT NULL AND data IS NULL)' +
    '  )' +
    ');'
  );

  Db.Exec(
    'CREATE INDEX IF NOT EXISTS idx_thumbnails_sha256 ' +
    'ON thumbnails(sha256);'
  );
  Db.Exec(
    'CREATE INDEX IF NOT EXISTS idx_thumbnails_storage_kind ' +
    'ON thumbnails(storage_kind);'
  );
end;

procedure InsertThumbVersionRow(
  Db: TSqliteDatabase;
  const Row: TThumbVersionRow
);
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

function ResolveThumbCreationDate(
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
  Result := FallbackNow;
end;

procedure MigrateThumbsDatabase(Db: TSqliteDatabase; FromVersion: Integer);
var
  WasQueryOnly: Boolean;
  NowTs, CreationDate: Int64;
  V: Integer;
  Row: TThumbVersionRow;
begin
  if (FromVersion < 0) or (FromVersion >= ThumbSchemaVersion) then
    raise Exception.CreateFmt(
      'Unsupported thumbnail schema migration from version %d to %d',
      [FromVersion, ThumbSchemaVersion]
    );

  WasQueryOnly := Db.OneInt64('PRAGMA query_only;') <> 0;
  if WasQueryOnly then
    Db.Exec('PRAGMA query_only = OFF;');
  try
    Db.BeginTransaction;
    try
      NowTs := UtcUnixNow;
      CreationDate := ResolveThumbCreationDate(Db, NowTs);
      for V := FromVersion to ThumbSchemaVersion - 1 do
      begin
        case V of
          0:
            begin
              CreateThumbTablesV1(Db);
              Row.TargetVersion := 1;
              Row.CreationDate := CreationDate;
              Row.ModificationDate := NowTs;
              InsertThumbVersionRow(Db, Row);
            end;
        else
          raise Exception.CreateFmt(
            'Unhandled thumbnail migration step from version %d', [V]
          );
        end;
      end;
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
