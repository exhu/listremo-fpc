unit lr_db_backup;

{$mode objfpc}{$H+}

interface

uses
  lr_sqlite;

function ProposeBackupPath(const DbPath: string): string;
procedure WriteDatabaseBackup(Db: TSqliteDatabase; const BackupPath: string);

implementation

uses
  SysUtils, lr_config;

function ProposeBackupPath(const DbPath: string): string;
var
  Prefix, Candidate: string;
  Idx: QWord;
begin
  if (Length(DbPath) >= 3) and
     (Copy(DbPath, Length(DbPath) - 2, 3) = '.db') then
    Prefix := Copy(DbPath, 1, Length(DbPath) - 3)
  else
    Prefix := DbPath;

  Idx := 1;
  while True do
  begin
    Candidate := Format('%s-backup-%d.db', [Prefix, Idx]);
    if not FileExists(Candidate) then
      Exit(Candidate);
    Inc(Idx);
  end;
end;

procedure WriteDatabaseBackup(Db: TSqliteDatabase; const BackupPath: string);
var
  WasQueryOnly: Boolean;
  Stmt: TSqliteStatement;
begin
  EnsureDbDirectory(BackupPath);
  if FileExists(BackupPath) then
    DeleteFile(BackupPath);

  WasQueryOnly := Db.OneInt64('PRAGMA query_only;') <> 0;
  if WasQueryOnly then
    Db.Exec('PRAGMA query_only = OFF;');
  try
    Stmt := Db.Prepare('VACUUM INTO ?;');
    try
      Stmt.BindText(1, BackupPath);
      Stmt.Exec;
    finally
      Stmt.Free;
    end;
  finally
    if WasQueryOnly then
      Db.Exec('PRAGMA query_only = ON;');
  end;
end;

end.
