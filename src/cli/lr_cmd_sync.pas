unit lr_cmd_sync;

{$mode objfpc}{$H+}
{$modeswitch nestedprocvars}

interface

uses
  lr_model, lr_cli_context;

function HandleSyncCommand(
  var Ctx: TAppContext;
  const Args: TStringArray
): Integer;

implementation

uses
  SysUtils, Classes,
  lr_version, lr_os, lr_args, lr_pattern, lr_sqlite, lr_db_conn,
  lr_db_locks, lr_db_repo, lr_progress, lr_scanner, lr_out_units,
  lr_out_console;

type
  TSyncArgs = record
    AllFlag: Boolean;
    DryRun: Boolean;
    NoBackup: Boolean;
    Force: Boolean;
    ForceHash: Boolean;
    NoProgress: Boolean;
    BreakLock: Boolean;
    Jobs: Cardinal;
    ProgressIntervalMs: Cardinal;
    Target: string;
  end;

  TRootSyncOutcome = record
    RootName: string;
    Success: Boolean;
    ErrMsg: string;
    ElapsedMs: Int64;
    Res: TSyncResult;
  end;
  TRootSyncOutcomeArray = array of TRootSyncOutcome;

function ParseSyncArgs(
  const Args: TStringArray;
  out Parsed: TSyncArgs
): Boolean;
var
  Cur: TArgCursor;
  Val: string;
  N: Int64;
begin
  Parsed := Default(TSyncArgs);
  Parsed.Jobs := 1;
  Parsed.ProgressIntervalMs := 1000;

  Cur := TArgCursor.Create(Args);
  while not Cur.Empty do
  begin
    if Cur.MatchFlag('--all') then
      Parsed.AllFlag := True
    else if Cur.MatchFlag('--dry-run') then
      Parsed.DryRun := True
    else if Cur.MatchFlag('--no-backup') then
      Parsed.NoBackup := True
    else if Cur.MatchFlag('--force') then
      Parsed.Force := True
    else if Cur.MatchFlag('--force-hash') then
      Parsed.ForceHash := True
    else if Cur.MatchFlag('--no-progress') then
      Parsed.NoProgress := True
    else if Cur.MatchFlag('--break-lock') then
      Parsed.BreakLock := True
    else if Cur.MatchFlag('-j', '--jobs') then
    begin
      if not Cur.NextValue('--jobs', Val) then
        Exit(False);
      if (not TryStrToInt64(Val, N)) or (N < 1) then
      begin
        WriteLn(StdErr, Format('Error: Invalid --jobs value ''%s''.', [Val]));
        Exit(False);
      end;
      Parsed.Jobs := Cardinal(N);
    end
    else if Cur.MatchFlag('--progress-interval') then
    begin
      if not Cur.NextValue('--progress-interval', Val) then
        Exit(False);
      if (not TryStrToInt64(Val, N)) or (N < 1) then
      begin
        WriteLn(StdErr, Format(
          'Error: Invalid --progress-interval value ''%s''.', [Val]
        ));
        Exit(False);
      end;
      Parsed.ProgressIntervalMs := Cardinal(N);
    end
    else if Cur.IsOption then
    begin
      WriteLn(StdErr, Format('Error: Unknown option ''%s'' for sync.', [Cur.Front]));
      Exit(False);
    end
    else if Parsed.Target = '' then
      Parsed.Target := Cur.Take
    else
    begin
      WriteLn(StdErr, Format('Error: Unexpected argument ''%s'' for sync.', [Cur.Front]));
      Exit(False);
    end;
  end;

  if (not Parsed.AllFlag) and (Parsed.Target = '') then
  begin
    WriteLn(StdErr, 'Usage: listremo sync <name|pattern> [opts] OR listremo sync --all [pattern] [opts]');
    Exit(False);
  end;
  Result := True;
end;

procedure PrintPathSection(const Title: string; const Paths: TStringArray);
var
  I: SizeInt;
begin
  if Length(Paths) = 0 then
    Exit;
  WriteLn(Format('  %s (%d):', [Title, Length(Paths)]));
  for I := 0 to High(Paths) do
    WriteLn('    ', Paths[I]);
end;

procedure PrintSyncOutcome(
  const Outcome: TRootSyncOutcome;
  DryRun: Boolean
);
var
  I: SizeInt;
begin
  if not Outcome.Success then
  begin
    WriteLn(StdErr, Format(
      'Sync failed for ''%s'': %s', [Outcome.RootName, Outcome.ErrMsg]
    ));
    Exit;
  end;

  if DryRun then
  begin
    WriteLn(Format(
      'Dry run ''%s'': %d files, %d dirs (%s), %d reused hashes (%s)',
      [
        Outcome.RootName,
        Outcome.Res.FileCount,
        Outcome.Res.DirCount,
        FormatSizeHuman(Outcome.Res.TotalSize),
        Outcome.Res.ReusedHashes,
        FormatDurationMs(Outcome.ElapsedMs)
      ]
    ));
    PrintPathSection('To sync', Outcome.Res.SyncedPaths);
    PrintPathSection('Ignored', Outcome.Res.IgnoredPaths);
    PrintPathSection('Removed', Outcome.Res.RemovedPaths);
  end
  else
  begin
    WriteLn(Format(
      'Synced ''%s'': %d files, %d dirs (%s), %d reused hashes in %s',
      [
        Outcome.RootName,
        Outcome.Res.FileCount,
        Outcome.Res.DirCount,
        FormatSizeHuman(Outcome.Res.TotalSize),
        Outcome.Res.ReusedHashes,
        FormatDurationMs(Outcome.ElapsedMs)
      ]
    ));
    PrintPathSection('Added', Outcome.Res.AddedPaths);
    PrintPathSection('Modified', Outcome.Res.ModifiedPaths);
    PrintPathSection('Hash mismatch', Outcome.Res.HashMismatchPaths);
    PrintPathSection('Metadata only', Outcome.Res.MetadataPaths);
    PrintPathSection('Removed', Outcome.Res.RemovedPaths);
    PrintPathSection('Ignored', Outcome.Res.IgnoredPaths);
  end;

  if Length(Outcome.Res.Errors) > 0 then
  begin
    WriteLn(StdErr, Format('  Errors (%d):', [Length(Outcome.Res.Errors)]));
    for I := 0 to High(Outcome.Res.Errors) do
      WriteLn(StdErr, Format(
        '    %s: %s',
        [Outcome.Res.Errors[I].Path, Outcome.Res.Errors[I].Message]
      ));
  end;
end;

function SyncSingleRootWithLock(
  Db: TSqliteDatabase;
  const Root: TRoot;
  const Parsed: TSyncArgs;
  Reporter: TConsoleProgressReporter
): TRootSyncOutcome;
var
  LockRepo: TSyncLockRepository;
  Req, Existing: TSyncLockInfo;
  Host: string;
  Pid: Integer;
  LockAcquired: Boolean;
  Opts: TSyncOptions;
  StartMs: QWord;

  procedure OnProg(const P: TSyncProgress);
  begin
    if Reporter <> nil then
      Reporter.Update(P);
  end;

begin
  Result := Default(TRootSyncOutcome);
  Result.RootName := Root.Name;
  StartMs := GetTickCount64;
  LockAcquired := False;
  Host := GetLocalHostName;
  Pid := CurrentProcessId;
  LockRepo := TSyncLockRepository.Create(Db);

  try
    if not Parsed.DryRun then
    begin
      Req.RootId := Root.Id;
      Req.Pid := Pid;
      Req.HostName := Host;
      Req.StartedAt := UtcUnixNow;

      if Parsed.BreakLock then
        LockRepo.BreakLock(Root.Id);

      if not LockRepo.AcquireLock(Req, Existing) then
      begin
        if (Existing.HostName = Host) and (not IsPidAlive(Existing.Pid)) then
        begin
          LockRepo.BreakLock(Root.Id);
          if not LockRepo.AcquireLock(Req, Existing) then
            raise Exception.CreateFmt(
              'Root ''%s'' is locked by PID %d on %s. Use --break-lock to override.',
              [Root.Name, Existing.Pid, Existing.HostName]
            );
        end
        else
          raise Exception.CreateFmt(
            'Root ''%s'' is locked by PID %d on %s. Use --break-lock to override.',
            [Root.Name, Existing.Pid, Existing.HostName]
          );
      end;
      LockAcquired := True;
    end;

    Opts := DefaultSyncOptions;
    Opts.Force := Parsed.Force;
    Opts.ForceHash := Parsed.ForceHash;
    Opts.DryRun := Parsed.DryRun;
    if (not Parsed.NoProgress) and (Reporter <> nil) then
      Opts.OnProgress := @OnProg;

    Result.Res := SyncRoot(Db, Root, Opts);
    Result.Success := True;
  except
    on E: Exception do
    begin
      Result.Success := False;
      Result.ErrMsg := E.Message;
    end;
  end;

  if Reporter <> nil then
    Reporter.Clear;
  if LockAcquired then
    try
      LockRepo.ReleaseLock(Root.Id, Pid, Host);
    except
      // Ignore lock release failure on cleanup
    end;
  Result.ElapsedMs := Int64(GetTickCount64 - StartMs);
end;

type
  TSyncWorkerPool = class
  public
    DbPath: string;
    BusyTimeoutMs: Cardinal;
    Parsed: TSyncArgs;
    Roots: TRootArray;
    Outcomes: TRootSyncOutcomeArray;
    NextIdx: SizeInt;
    Lock: TRTLCriticalSection;
    constructor Create;
    destructor Destroy; override;
    function TakeNextIndex(out Idx: SizeInt): Boolean;
  end;

  TSyncWorkerThread = class(TThread)
  private
    FPool: TSyncWorkerPool;
  protected
    procedure Execute; override;
  public
    constructor Create(APool: TSyncWorkerPool);
  end;

constructor TSyncWorkerPool.Create;
begin
  inherited Create;
  InitCriticalSection(Lock);
  NextIdx := 0;
end;

destructor TSyncWorkerPool.Destroy;
begin
  DoneCriticalSection(Lock);
  inherited Destroy;
end;

function TSyncWorkerPool.TakeNextIndex(out Idx: SizeInt): Boolean;
begin
  EnterCriticalSection(Lock);
  try
    if NextIdx >= Length(Roots) then
      Exit(False);
    Idx := NextIdx;
    Inc(NextIdx);
    Result := True;
  finally
    LeaveCriticalSection(Lock);
  end;
end;

constructor TSyncWorkerThread.Create(APool: TSyncWorkerPool);
begin
  inherited Create(True);
  FreeOnTerminate := False;
  FPool := APool;
end;

procedure TSyncWorkerThread.Execute;
var
  Idx: SizeInt;
  WorkerDb: TSqliteDatabase;
begin
  WorkerDb := OpenWorkerDatabase(FPool.DbPath, FPool.BusyTimeoutMs);
  try
    while FPool.TakeNextIndex(Idx) do
      FPool.Outcomes[Idx] := SyncSingleRootWithLock(
        WorkerDb, FPool.Roots[Idx], FPool.Parsed, nil
      );
  finally
    WorkerDb.Free;
  end;
end;

function HandleSyncCommand(
  var Ctx: TAppContext;
  const Args: TStringArray
): Integer;
var
  Parsed: TSyncArgs;
  RootRepo: TRootRepository;
  Pat: TNamePattern;
  Roots: TRootArray;
  Outcomes: TRootSyncOutcomeArray;
  Reporter: TConsoleProgressReporter;
  Pool: TSyncWorkerPool;
  Threads: array of TSyncWorkerThread;
  WorkerCount, I: SizeInt;
  HadFailure: Boolean;
begin
  if not ParseSyncArgs(Args, Parsed) then
    Exit(1);
  if (not Parsed.DryRun) and (not RequireWritable(Ctx.DbCtx, SchemaVersion)) then
    Exit(1);

  RootRepo := TRootRepository.Create(Ctx.DbCtx.Db);
  if Parsed.AllFlag then
  begin
    if Parsed.Target <> '' then
    begin
      Pat.Text := Parsed.Target;
      Pat.UseGlob := False;
      Roots := RootRepo.FindByNamePattern(Pat);
    end
    else
      Roots := RootRepo.ListRoots;
    if Length(Roots) = 0 then
    begin
      WriteLn(StdErr, 'Error: No matching roots found to sync.');
      Exit(1);
    end;
  end
  else
  begin
    Pat.Text := Parsed.Target;
    Pat.UseGlob := False;
    Roots := RootRepo.FindByNamePattern(Pat);
    if Length(Roots) = 0 then
    begin
      WriteLn(StdErr, Format('Error: Root ''%s'' not found.', [Parsed.Target]));
      Exit(1);
    end;
    if Length(Roots) > 1 then
    begin
      WriteLn(StdErr, Format(
        'Error: Pattern ''%s'' matched %d roots. Use --all to sync multiple roots.',
        [Parsed.Target, Length(Roots)]
      ));
      Exit(1);
    end;
  end;

  if not Parsed.DryRun then
    if not PromptAndWriteBackup(Ctx.DbCtx, Parsed.NoBackup) then
      Exit(1);

  SetLength(Outcomes, Length(Roots));
  if (Parsed.Jobs > 1) and (Length(Roots) > 1) and
     (Ctx.DbCtx.DbPath <> ':memory:') then
  begin
    WorkerCount := Parsed.Jobs;
    if WorkerCount > Length(Roots) then
      WorkerCount := Length(Roots);
    Pool := TSyncWorkerPool.Create;
    try
      Pool.DbPath := Ctx.DbCtx.DbPath;
      Pool.BusyTimeoutMs := Ctx.DbCtx.BusyTimeoutMs;
      Pool.Parsed := Parsed;
      Pool.Roots := Roots;
      SetLength(Pool.Outcomes, Length(Roots));
      SetLength(Threads, WorkerCount);
      for I := 0 to WorkerCount - 1 do
      begin
        Threads[I] := TSyncWorkerThread.Create(Pool);
        Threads[I].Start;
      end;
      for I := 0 to WorkerCount - 1 do
      begin
        Threads[I].WaitFor;
        Threads[I].Free;
      end;
      Outcomes := Pool.Outcomes;
    finally
      Pool.Free;
    end;
  end
  else
  begin
    Reporter := nil;
    if not Parsed.NoProgress then
      Reporter := TConsoleProgressReporter.Create(
        Ctx.OutOpts, Parsed.ProgressIntervalMs
      );
    try
      for I := 0 to High(Roots) do
        Outcomes[I] := SyncSingleRootWithLock(
          Ctx.DbCtx.Db, Roots[I], Parsed, Reporter
        );
    finally
      Reporter.Free;
    end;
  end;

  HadFailure := False;
  for I := 0 to High(Outcomes) do
  begin
    PrintSyncOutcome(Outcomes[I], Parsed.DryRun);
    if not Outcomes[I].Success then
      HadFailure := True;
  end;

  if HadFailure then
    Result := 1
  else
    Result := 0;
end;

end.
