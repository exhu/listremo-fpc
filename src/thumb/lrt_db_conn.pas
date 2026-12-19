unit lrt_db_conn;

{$mode objfpc}{$H+}

interface

uses
  lr_sqlite, lr_db_conn;

function OpenThumbsDatabaseChecked(
  const DbPath: string;
  BusyTimeoutMs: Cardinal = 60000
): TDbOpenResult;
function OpenThumbsDatabaseReadOnly(
  const DbPath: string;
  BusyTimeoutMs: Cardinal;
  out Db: TSqliteDatabase;
  out DbSchemaVer: Integer;
  out ErrMsg: string
): Boolean;

implementation

uses
  SysUtils, lr_version, lr_os, lr_config, lr_db_schema, lr_db_migration,
  lrt_db_migration;

function OpenThumbsDatabaseChecked(
  const DbPath: string;
  BusyTimeoutMs: Cardinal
): TDbOpenResult;
var
  Db: TSqliteDatabase;
  DbVer: Integer;
  NowTs: Int64;
  Row: TThumbVersionRow;
begin
  Assert(DbPath <> '', 'DbPath cannot be empty');
  EnsureDbDirectory(DbPath);

  Db := OpenRawConnection(DbPath, BusyTimeoutMs);
  try
    if not HasExistingTables(Db) then
    begin
      ApplyWritePragmas(Db);
      CreateThumbTablesV1(Db);
      NowTs := UtcUnixNow;
      Row.TargetVersion := ThumbSchemaVersion;
      Row.CreationDate := NowTs;
      Row.ModificationDate := NowTs;
      InsertThumbVersionRow(Db, Row);
      Result.Db := Db;
      Result.DbSchemaVersion := ThumbSchemaVersion;
      Result.IsReadOnly := False;
      Exit;
    end;

    DbVer := ReadDbSchemaVersion(Db);
    if DbVer <> ThumbSchemaVersion then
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

function OpenThumbsDatabaseReadOnly(
  const DbPath: string;
  BusyTimeoutMs: Cardinal;
  out Db: TSqliteDatabase;
  out DbSchemaVer: Integer;
  out ErrMsg: string
): Boolean;
begin
  Db := nil;
  DbSchemaVer := 0;
  ErrMsg := '';
  if (DbPath = '') or (not FileExists(DbPath)) then
  begin
    ErrMsg := 'Thumbnail database does not exist: ' + DbPath;
    Exit(False);
  end;
  try
    Db := OpenReadOnlyDatabase(DbPath, BusyTimeoutMs);
  except
    on E: Exception do
    begin
      ErrMsg := 'Failed to open thumbnail database: ' + E.Message;
      Exit(False);
    end;
  end;
  if not TableExists(Db, 'thumbnails') then
  begin
    Db.Free;
    Db := nil;
    ErrMsg := 'Thumbnail database is missing required ''thumbnails'' table.';
    Exit(False);
  end;
  DbSchemaVer := ReadDbSchemaVersion(Db);
  Result := True;
end;

end.
