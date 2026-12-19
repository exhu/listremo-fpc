unit lr_db_schema;

{$mode objfpc}{$H+}

interface

uses
  lr_sqlite;

function TableExists(Db: TSqliteDatabase; const TableName: string): Boolean;
function ColumnExists(
  Db: TSqliteDatabase;
  const TableName, ColumnName: string
): Boolean;

implementation

uses
  SysUtils;

function IsValidSqlIdentifier(const Name: string): Boolean;
var
  I: SizeInt;
  C: Char;
begin
  if Name = '' then
    Exit(False);
  for I := 1 to Length(Name) do
  begin
    C := Name[I];
    if not (((C >= 'a') and (C <= 'z')) or
            ((C >= 'A') and (C <= 'Z')) or
            ((C >= '0') and (C <= '9')) or
            (C = '_')) then
      Exit(False);
  end;
  Result := True;
end;

function TableExists(Db: TSqliteDatabase; const TableName: string): Boolean;
var
  Stmt: TSqliteStatement;
begin
  Stmt := Db.Prepare(
    'SELECT 1 FROM sqlite_master WHERE type = ''table'' AND name = ? LIMIT 1;'
  );
  try
    Stmt.BindText(1, TableName);
    Result := Stmt.Step;
  finally
    Stmt.Free;
  end;
end;

function ColumnExists(
  Db: TSqliteDatabase;
  const TableName, ColumnName: string
): Boolean;
var
  Stmt: TSqliteStatement;
begin
  if not IsValidSqlIdentifier(TableName) then
    raise Exception.Create('Invalid SQL identifier');
  Stmt := Db.Prepare(Format('PRAGMA table_info("%s");', [TableName]));
  try
    Result := False;
    while Stmt.Step do
      if Stmt.ColumnText(1) = ColumnName then
        Exit(True);
  finally
    Stmt.Free;
  end;
end;

end.
