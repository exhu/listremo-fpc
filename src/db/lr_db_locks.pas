unit lr_db_locks;

{$mode objfpc}{$H+}
{$modeswitch advancedrecords}

interface

uses
  lr_sqlite;

type
  TSyncLockInfo = record
    RootId: Int64;
    Pid: Integer;
    HostName: string;
    StartedAt: Int64;
  end;

  TSyncLockRepository = record
  private
    FDb: TSqliteDatabase;
  public
    class function Create(Db: TSqliteDatabase): TSyncLockRepository; static;
    function AcquireLock(
      const Req: TSyncLockInfo;
      out Existing: TSyncLockInfo
    ): Boolean;
    function ReleaseLock(
      RootId: Int64;
      Pid: Integer;
      const HostName: string
    ): Boolean;
    function BreakLock(RootId: Int64): Boolean;
    function GetLock(RootId: Int64; out Info: TSyncLockInfo): Boolean;
  end;

implementation

class function TSyncLockRepository.Create(
  Db: TSqliteDatabase
): TSyncLockRepository;
begin
  Result.FDb := Db;
end;

function TSyncLockRepository.GetLock(
  RootId: Int64;
  out Info: TSyncLockInfo
): Boolean;
var
  Stmt: TSqliteStatement;
begin
  Info := Default(TSyncLockInfo);
  Stmt := FDb.Prepare(
    'SELECT pid, started_at, hostname FROM sync_locks WHERE root_id = ?;'
  );
  try
    Stmt.BindInt64(1, RootId);
    if not Stmt.Step then
      Exit(False);
    Info.RootId := RootId;
    Info.Pid := Stmt.ColumnInt(0);
    Info.StartedAt := Stmt.ColumnInt64(1);
    Info.HostName := Stmt.ColumnText(2);
    Result := True;
  finally
    Stmt.Free;
  end;
end;

function TSyncLockRepository.AcquireLock(
  const Req: TSyncLockInfo;
  out Existing: TSyncLockInfo
): Boolean;
var
  Found: TSyncLockInfo;
  Stmt: TSqliteStatement;
begin
  Existing := Default(TSyncLockInfo);
  Result := False;
  FDb.BeginTransaction;
  try
    if GetLock(Req.RootId, Found) then
    begin
      FDb.CommitTransaction;
      Existing := Found;
      Exit(False);
    end;
    Stmt := FDb.Prepare(
      'INSERT INTO sync_locks (root_id, pid, started_at, hostname) ' +
      'VALUES (?, ?, ?, ?);'
    );
    try
      Stmt.BindInt64(1, Req.RootId);
      Stmt.BindInt64(2, Req.Pid);
      Stmt.BindInt64(3, Req.StartedAt);
      Stmt.BindText(4, Req.HostName);
      Stmt.Exec;
    finally
      Stmt.Free;
    end;
    FDb.CommitTransaction;
    Result := True;
  except
    FDb.RollbackTransaction;
    raise;
  end;
end;

function TSyncLockRepository.ReleaseLock(
  RootId: Int64;
  Pid: Integer;
  const HostName: string
): Boolean;
var
  Stmt: TSqliteStatement;
begin
  FDb.BeginTransaction;
  try
    Stmt := FDb.Prepare(
      'DELETE FROM sync_locks ' +
      'WHERE root_id = ? AND pid = ? AND hostname = ?;'
    );
    try
      Stmt.BindInt64(1, RootId);
      Stmt.BindInt64(2, Pid);
      Stmt.BindText(3, HostName);
      Stmt.Exec;
      Result := FDb.Changes > 0;
    finally
      Stmt.Free;
    end;
    FDb.CommitTransaction;
  except
    FDb.RollbackTransaction;
    raise;
  end;
end;

function TSyncLockRepository.BreakLock(RootId: Int64): Boolean;
var
  Stmt: TSqliteStatement;
begin
  FDb.BeginTransaction;
  try
    Stmt := FDb.Prepare('DELETE FROM sync_locks WHERE root_id = ?;');
    try
      Stmt.BindInt64(1, RootId);
      Stmt.Exec;
      Result := FDb.Changes > 0;
    finally
      Stmt.Free;
    end;
    FDb.CommitTransaction;
  except
    FDb.RollbackTransaction;
    raise;
  end;
end;

end.
