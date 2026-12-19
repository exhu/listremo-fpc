unit lr_sqlite;

{$mode objfpc}{$H+}

interface

uses
  SysUtils, ctypes, sqlite3dyn;

type
  ESqliteError = class(Exception)
  public
    ErrorCode: cint;
    constructor CreateCode(ACode: cint; const AMsg: string);
  end;

  TSqliteDatabase = class;

  TSqliteStatement = class
  private
    FDb: TSqliteDatabase;
    FStmt: psqlite3_stmt;
    procedure CheckCode(Code: cint; const Context: string);
  public
    constructor Create(ADb: TSqliteDatabase; const Sql: string);
    destructor Destroy; override;

    procedure Reset;
    procedure ClearBindings;
    procedure BindInt64(Index: cint; Val: Int64);
    procedure BindNull(Index: cint);
    procedure BindText(Index: cint; const Val: string);
    procedure BindBlob(Index: cint; const Data: TBytes);

    function Step: Boolean;
    procedure Exec;

    function ColumnIsNull(Col: cint): Boolean;
    function ColumnInt64(Col: cint): Int64;
    function ColumnInt(Col: cint): Integer;
    function ColumnText(Col: cint): string;
    function ColumnBlob(Col: cint): TBytes;
  end;

  TSqliteDatabase = class
  private
    FHandle: psqlite3;
    FClosed: Boolean;
    procedure CheckCode(Code: cint; const Context: string);
  public
    constructor Create(const Path: string; ReadOnly: Boolean = False);
    destructor Destroy; override;

    procedure Close;
    procedure Exec(const Sql: string);
    function Prepare(const Sql: string): TSqliteStatement;

    function LastInsertRowId: Int64;
    function Changes: Integer;

    function OneInt64(const Sql: string): Int64;
    function OneString(const Sql: string): string;

    procedure BeginTransaction;
    procedure CommitTransaction;
    procedure RollbackTransaction;

    property Handle: psqlite3 read FHandle;
    property IsClosed: Boolean read FClosed;
  end;

implementation

var
  SqliteLock: TRTLCriticalSection;
  SqliteRefCount: Integer = 0;

procedure AcquireSqliteLib;
begin
  EnterCriticalSection(SqliteLock);
  try
    if SqliteRefCount = 0 then
      InitializeSqlite(Sqlite3Lib);
    Inc(SqliteRefCount);
  finally
    LeaveCriticalSection(SqliteLock);
  end;
end;

procedure ReleaseSqliteLib;
begin
  EnterCriticalSection(SqliteLock);
  try
    if SqliteRefCount > 0 then
    begin
      Dec(SqliteRefCount);
      if SqliteRefCount = 0 then
        ReleaseSqlite;
    end;
  finally
    LeaveCriticalSection(SqliteLock);
  end;
end;

constructor ESqliteError.CreateCode(ACode: cint; const AMsg: string);
begin
  inherited Create(AMsg);
  ErrorCode := ACode;
end;

constructor TSqliteStatement.Create(ADb: TSqliteDatabase; const Sql: string);
var
  Code: cint;
  Tail: PAnsiChar;
begin
  inherited Create;
  FDb := ADb;
  FStmt := nil;
  Tail := nil;
  Code := sqlite3_prepare_v2(
    FDb.Handle, PAnsiChar(Sql), Length(Sql), @FStmt, @Tail
  );
  CheckCode(Code, 'sqlite3_prepare_v2');
end;

destructor TSqliteStatement.Destroy;
begin
  if FStmt <> nil then
  begin
    sqlite3_finalize(FStmt);
    FStmt := nil;
  end;
  inherited Destroy;
end;

procedure TSqliteStatement.CheckCode(Code: cint; const Context: string);
var
  Msg: PAnsiChar;
begin
  if (Code <> SQLITE_OK) and (Code <> SQLITE_ROW) and (Code <> SQLITE_DONE) then
  begin
    Msg := sqlite3_errmsg(FDb.Handle);
    if Msg <> nil then
      raise ESqliteError.CreateCode(
        Code, Format('%s failed (%d): %s', [Context, Code, string(Msg)])
      )
    else
      raise ESqliteError.CreateCode(
        Code, Format('%s failed (%d)', [Context, Code])
      );
  end;
end;

procedure TSqliteStatement.Reset;
begin
  CheckCode(sqlite3_reset(FStmt), 'sqlite3_reset');
end;

procedure TSqliteStatement.ClearBindings;
begin
  CheckCode(sqlite3_clear_bindings(FStmt), 'sqlite3_clear_bindings');
end;

procedure TSqliteStatement.BindInt64(Index: cint; Val: Int64);
begin
  CheckCode(sqlite3_bind_int64(FStmt, Index, Val), 'sqlite3_bind_int64');
end;

procedure TSqliteStatement.BindNull(Index: cint);
begin
  CheckCode(sqlite3_bind_null(FStmt, Index), 'sqlite3_bind_null');
end;

procedure TSqliteStatement.BindText(Index: cint; const Val: string);
begin
  CheckCode(
    sqlite3_bind_text(
      FStmt, Index, PAnsiChar(Val), Length(Val),
      sqlite3_destructor_type(PtrInt(-1))
    ),
    'sqlite3_bind_text'
  );
end;

procedure TSqliteStatement.BindBlob(Index: cint; const Data: TBytes);
var
  P: Pointer;
begin
  if Length(Data) > 0 then
    P := @Data[0]
  else
    P := Pointer(PtrUInt(1));
  CheckCode(
    sqlite3_bind_blob(
      FStmt, Index, P, Length(Data),
      sqlite3_destructor_type(PtrInt(-1))
    ),
    'sqlite3_bind_blob'
  );
end;

function TSqliteStatement.Step: Boolean;
var
  Code: cint;
begin
  Code := sqlite3_step(FStmt);
  if Code = SQLITE_ROW then
    Exit(True);
  if Code = SQLITE_DONE then
    Exit(False);
  CheckCode(Code, 'sqlite3_step');
  Result := False;
end;

procedure TSqliteStatement.Exec;
begin
  while Step do
    ;
end;

function TSqliteStatement.ColumnIsNull(Col: cint): Boolean;
begin
  Result := sqlite3_column_type(FStmt, Col) = SQLITE_NULL;
end;

function TSqliteStatement.ColumnInt64(Col: cint): Int64;
begin
  Result := sqlite3_column_int64(FStmt, Col);
end;

function TSqliteStatement.ColumnInt(Col: cint): Integer;
begin
  Result := Integer(sqlite3_column_int64(FStmt, Col));
end;

function TSqliteStatement.ColumnText(Col: cint): string;
var
  P: PAnsiChar;
  Len: cint;
begin
  if ColumnIsNull(Col) then
    Exit('');
  P := sqlite3_column_text(FStmt, Col);
  Len := sqlite3_column_bytes(FStmt, Col);
  if (P = nil) or (Len <= 0) then
    Exit('');
  SetString(Result, P, Len);
end;

function TSqliteStatement.ColumnBlob(Col: cint): TBytes;
var
  P: Pointer;
  Len: cint;
begin
  Result := nil;
  if ColumnIsNull(Col) then
    Exit;
  P := sqlite3_column_blob(FStmt, Col);
  Len := sqlite3_column_bytes(FStmt, Col);
  if (P = nil) or (Len <= 0) then
    Exit;
  SetLength(Result, Len);
  Move(P^, Result[0], Len);
end;

constructor TSqliteDatabase.Create(const Path: string; ReadOnly: Boolean);
var
  Flags, Code: cint;
  Msg: PAnsiChar;
  ErrStr: string;
begin
  inherited Create;
  FHandle := nil;
  FClosed := True;
  AcquireSqliteLib;
  try
    if ReadOnly then
      Flags := SQLITE_OPEN_READONLY or SQLITE_OPEN_FULLMUTEX
    else
      Flags := SQLITE_OPEN_READWRITE or SQLITE_OPEN_CREATE or
               SQLITE_OPEN_FULLMUTEX;
    Code := sqlite3_open_v2(PAnsiChar(Path), @FHandle, Flags, nil);
    if Code <> SQLITE_OK then
    begin
      ErrStr := Format('sqlite3_open_v2 failed (%d)', [Code]);
      if FHandle <> nil then
      begin
        Msg := sqlite3_errmsg(FHandle);
        if Msg <> nil then
          ErrStr := ErrStr + ': ' + string(Msg);
        sqlite3_close(FHandle);
        FHandle := nil;
      end;
      ReleaseSqliteLib;
      raise ESqliteError.CreateCode(Code, ErrStr);
    end;
    FClosed := False;
  except
    if FClosed and (FHandle = nil) then
      ;
    raise;
  end;
end;

destructor TSqliteDatabase.Destroy;
begin
  Close;
  inherited Destroy;
end;

procedure TSqliteDatabase.Close;
begin
  if not FClosed then
  begin
    if FHandle <> nil then
    begin
      sqlite3_close(FHandle);
      FHandle := nil;
    end;
    FClosed := True;
    ReleaseSqliteLib;
  end;
end;

procedure TSqliteDatabase.CheckCode(Code: cint; const Context: string);
var
  Msg: PAnsiChar;
begin
  if Code <> SQLITE_OK then
  begin
    Msg := sqlite3_errmsg(FHandle);
    if Msg <> nil then
      raise ESqliteError.CreateCode(
        Code, Format('%s failed (%d): %s', [Context, Code, string(Msg)])
      )
    else
      raise ESqliteError.CreateCode(
        Code, Format('%s failed (%d)', [Context, Code])
      );
  end;
end;

procedure TSqliteDatabase.Exec(const Sql: string);
var
  Code: cint;
  ErrMsg: PAnsiChar;
  MsgStr: string;
begin
  ErrMsg := nil;
  Code := sqlite3_exec(FHandle, PAnsiChar(Sql), nil, nil, @ErrMsg);
  if Code <> SQLITE_OK then
  begin
    if ErrMsg <> nil then
    begin
      MsgStr := string(ErrMsg);
      sqlite3_free(ErrMsg);
      raise ESqliteError.CreateCode(
        Code, Format('SQL error (%d): %s', [Code, MsgStr])
      );
    end;
    CheckCode(Code, 'sqlite3_exec');
  end;
end;

function TSqliteDatabase.Prepare(const Sql: string): TSqliteStatement;
begin
  Result := TSqliteStatement.Create(Self, Sql);
end;

function TSqliteDatabase.LastInsertRowId: Int64;
begin
  Result := sqlite3_last_insert_rowid(FHandle);
end;

function TSqliteDatabase.Changes: Integer;
begin
  Result := Integer(sqlite3_changes(FHandle));
end;

function TSqliteDatabase.OneInt64(const Sql: string): Int64;
var
  Stmt: TSqliteStatement;
begin
  Stmt := Prepare(Sql);
  try
    if not Stmt.Step then
      raise ESqliteError.CreateCode(SQLITE_DONE, 'Query returned no rows.');
    Result := Stmt.ColumnInt64(0);
  finally
    Stmt.Free;
  end;
end;

function TSqliteDatabase.OneString(const Sql: string): string;
var
  Stmt: TSqliteStatement;
begin
  Stmt := Prepare(Sql);
  try
    if not Stmt.Step then
      raise ESqliteError.CreateCode(SQLITE_DONE, 'Query returned no rows.');
    Result := Stmt.ColumnText(0);
  finally
    Stmt.Free;
  end;
end;

procedure TSqliteDatabase.BeginTransaction;
begin
  Exec('BEGIN IMMEDIATE;');
end;

procedure TSqliteDatabase.CommitTransaction;
begin
  Exec('COMMIT;');
end;

procedure TSqliteDatabase.RollbackTransaction;
begin
  try
    Exec('ROLLBACK;');
  except
    // Ignore rollback errors if no transaction is active.
  end;
end;

initialization
  InitCriticalSection(SqliteLock);

finalization
  DoneCriticalSection(SqliteLock);

end.
