unit lrt_cmd_generate;

{$mode objfpc}{$H+}

interface

uses
  lr_model, lrt_cli_context;

function HandleThumbGenerateCommand(
  var Ctx: TThumbContext;
  const Args: TStringArray
): Integer;

implementation

uses
  SysUtils, Classes, BaseUnix,
  lr_os, lr_args, lr_sqlite,
  lrt_model, lrt_storage, lrt_encoder, lrt_db_repo, lrt_db_catalog;

type
  TGenerateArgs = record
    AllFlag: Boolean;
    UseGlob: Boolean;
    Sizes: TCardinalArray;
    Format: TThumbFormat;
    Quality: Cardinal;
    Storage: TStorageMode;
    InlineThreshold: SizeUInt;
    Backend: TEncoderBackend;
    Media: TMediaFilter;
    Jobs: Cardinal;
    Force: Boolean;
    DryRun: Boolean;
    NoProgress: Boolean;
    Targets: TStringArray;
  end;

  TGenerateTask = record
    Sha256: string;
    SourcePath: string;
    IsVideo: Boolean;
    Sizes: TCardinalArray;
  end;
  TGenerateTaskArray = array of TGenerateTask;

  TGenerateWorkerPool = class
  public
    Ctx: TThumbContext;
    Parsed: TGenerateArgs;
    Existing: TThumbExistingMap;
    Tasks: TGenerateTaskArray;
    TempDir: string;
    HasFfprobe: Boolean;
    NextIdx: SizeInt;
    DoneTasks: SizeInt;
    GeneratedCnt: SizeUInt;
    FailedCnt: SizeUInt;
    FailedFiles: TStringList;
    PendingRecords: TThumbRecordArray;
    PendingCount: SizeInt;
    Lock: TRTLCriticalSection;
    Repo: TThumbRepository;
    constructor Create;
    destructor Destroy; override;
    function TakeNext(out Idx: SizeInt): Boolean;
    procedure FlushLocked;
    procedure RecordSuccess(const Rec: TThumbRecord);
    procedure RecordFailure(const Path: string);
  end;

  TGenerateWorkerThread = class(TThread)
  private
    FPool: TGenerateWorkerPool;
  protected
    procedure Execute; override;
  public
    constructor Create(APool: TGenerateWorkerPool);
  end;

constructor TGenerateWorkerPool.Create;
begin
  inherited Create;
  InitCriticalSection(Lock);
  FailedFiles := TStringList.Create;
  FailedFiles.Sorted := True;
  FailedFiles.Duplicates := dupIgnore;
  NextIdx := 0;
  DoneTasks := 0;
  GeneratedCnt := 0;
  FailedCnt := 0;
  PendingCount := 0;
end;

destructor TGenerateWorkerPool.Destroy;
begin
  FailedFiles.Free;
  DoneCriticalSection(Lock);
  inherited Destroy;
end;

function TGenerateWorkerPool.TakeNext(out Idx: SizeInt): Boolean;
begin
  EnterCriticalSection(Lock);
  try
    if NextIdx >= Length(Tasks) then
      Exit(False);
    Idx := NextIdx;
    Inc(NextIdx);
    Result := True;
  finally
    LeaveCriticalSection(Lock);
  end;
end;

procedure TGenerateWorkerPool.FlushLocked;
var
  Slice: TThumbRecordArray;
begin
  if PendingCount = 0 then
    Exit;
  Slice := Copy(PendingRecords, 0, PendingCount);
  Repo.UpsertBatch(Slice);
  PendingCount := 0;
end;

procedure TGenerateWorkerPool.RecordSuccess(const Rec: TThumbRecord);
var
  Key: TThumbKey;
  OldEx: TThumbExisting;
  OldFull: string;
begin
  EnterCriticalSection(Lock);
  try
    Key.Sha256 := Rec.Sha256;
    Key.MaxSize := Rec.MaxSize;
    Key.Format := Rec.Format;
    if Existing.TryGetValue(Key.ToMapKey, OldEx) then
    begin
      if (OldEx.StorageKind = skDir) and (Rec.StorageKind = skDb) and
         (OldEx.RelPath <> '') then
      begin
        OldFull := ResolveExternalPath(Ctx.DataDir, OldEx.RelPath);
        if RemoveExternalFile(OldFull) then
          PruneEmptyParentDirs(ExtractFileDir(OldFull), Ctx.DataDir);
      end;
    end;

    if PendingCount >= Length(PendingRecords) then
    begin
      if Length(PendingRecords) = 0 then
        SetLength(PendingRecords, DefaultBatchSize)
      else
        SetLength(PendingRecords, Length(PendingRecords) * 2);
    end;
    PendingRecords[PendingCount] := Rec;
    Inc(PendingCount);
    Inc(GeneratedCnt);
    if PendingCount >= DefaultBatchSize then
      FlushLocked;
  finally
    LeaveCriticalSection(Lock);
  end;
end;

procedure TGenerateWorkerPool.RecordFailure(const Path: string);
begin
  EnterCriticalSection(Lock);
  try
    Inc(FailedCnt);
    FailedFiles.Add(Path);
  finally
    LeaveCriticalSection(Lock);
  end;
end;

constructor TGenerateWorkerThread.Create(APool: TGenerateWorkerPool);
begin
  inherited Create(True);
  FreeOnTerminate := False;
  FPool := APool;
end;

procedure TGenerateWorkerThread.Execute;
var
  Idx, SIdx: SizeInt;
  Task: TGenerateTask;
  SeekSec, Dur: Double;
  Req: TEncodeRequest;
  Enc: TEncodedThumbnail;
  Kind: TStorageKind;
  RelPath, FullPath: string;
  Rec: TThumbRecord;
begin
  while FPool.TakeNext(Idx) do
  begin
    Task := FPool.Tasks[Idx];
    SeekSec := 0.0;
    if Task.IsVideo and FPool.HasFfprobe then
    begin
      Dur := ProbeVideoDuration(Task.SourcePath);
      SeekSec := ComputeVideoSeekSeconds(Dur);
    end;

    for SIdx := 0 to High(Task.Sizes) do
    begin
      try
        Req := Default(TEncodeRequest);
        Req.Backend := FPool.Parsed.Backend;
        Req.SrcPath := Task.SourcePath;
        Req.Format := FPool.Parsed.Format;
        Req.MaxSize := Task.Sizes[SIdx];
        Req.Quality := FPool.Parsed.Quality;
        Req.TempDir := FPool.TempDir;
        Req.IsVideo := Task.IsVideo;
        Req.SeekSeconds := SeekSec;

        Enc := EncodeThumbnail(Req);
        Kind := ResolveStorageKind(
          FPool.Parsed.Storage, Length(Enc.Data), FPool.Parsed.InlineThreshold
        );

        Rec := Default(TThumbRecord);
        Rec.Sha256 := Task.Sha256;
        Rec.MaxSize := Task.Sizes[SIdx];
        Rec.Format := FPool.Parsed.Format;
        Rec.Width := Enc.Width;
        Rec.Height := Enc.Height;
        Rec.ByteSize := Length(Enc.Data);
        Rec.Quality := FPool.Parsed.Quality;
        Rec.StorageKind := Kind;
        Rec.CreatedAt := UtcUnixNow;

        if Kind = skDir then
        begin
          RelPath := BuildThumbRelPath(
            Task.Sha256, Task.Sizes[SIdx], FPool.Parsed.Format
          );
          FullPath := ResolveExternalPath(FPool.Ctx.DataDir, RelPath);
          WriteFileAtomic(FullPath, Enc.Data);
          Rec.RelPath := RelPath;
        end
        else
          Rec.Data := Enc.Data;

        FPool.RecordSuccess(Rec);
      except
        FPool.RecordFailure(Task.SourcePath);
      end;
    end;

    EnterCriticalSection(FPool.Lock);
    try
      Inc(FPool.DoneTasks);
      if (not FPool.Parsed.NoProgress) and IsStdoutTty then
      begin
        Write(StdOut, Format(#13'  Generating: %d/%d files...', [
          FPool.DoneTasks, Length(FPool.Tasks)
        ]));
        Flush(StdOut);
      end;
    finally
      LeaveCriticalSection(FPool.Lock);
    end;
  end;
end;

function ParseGenerateArgs(
  const Args: TStringArray;
  out Parsed: TGenerateArgs
): Boolean;
var
  Cur: TArgCursor;
  Val, ErrMsg: string;
  N: Int64;
begin
  Parsed := Default(TGenerateArgs);
  SetLength(Parsed.Sizes, 1);
  Parsed.Sizes[0] := DefaultThumbSize;
  Parsed.Format := tfWebp;
  Parsed.Quality := DefaultThumbQuality;
  Parsed.Storage := smMixed;
  Parsed.InlineThreshold := DefaultInlineThreshold;
  Parsed.Backend := ebAuto;
  Parsed.Media := mfAll;
  Parsed.Jobs := 1;

  Cur := TArgCursor.Create(Args);
  while not Cur.Empty do
  begin
    if Cur.MatchFlag('--all') then
      Parsed.AllFlag := True
    else if Cur.MatchFlag('--glob') then
      Parsed.UseGlob := True
    else if Cur.MatchFlag('--force') then
      Parsed.Force := True
    else if Cur.MatchFlag('--dry-run') then
      Parsed.DryRun := True
    else if Cur.MatchFlag('--no-progress') then
      Parsed.NoProgress := True
    else if Cur.MatchFlag('--size', '--sizes') then
    begin
      if not Cur.NextValue('--sizes', Val) then
        Exit(False);
      if not ParseSizesList(Val, Parsed.Sizes, ErrMsg) then
      begin
        WriteLn(StdErr, 'Error: ', ErrMsg);
        Exit(False);
      end;
    end
    else if Cur.MatchFlag('--format') then
    begin
      if not Cur.NextValue('--format', Val) then
        Exit(False);
      if not ParseThumbFormat(Val, Parsed.Format) then
      begin
        WriteLn(StdErr, Format('Error: Invalid format ''%s''.', [Val]));
        Exit(False);
      end;
    end
    else if Cur.MatchFlag('--quality') then
    begin
      if not Cur.NextValue('--quality', Val) then
        Exit(False);
      if (not TryStrToInt64(Val, N)) or (N < 1) or (N > 100) then
      begin
        WriteLn(StdErr, Format('Error: Invalid --quality ''%s'' (1-100).', [Val]));
        Exit(False);
      end;
      Parsed.Quality := Cardinal(N);
    end
    else if Cur.MatchFlag('--storage') then
    begin
      if not Cur.NextValue('--storage', Val) then
        Exit(False);
      if not ParseStorageMode(Val, Parsed.Storage) then
      begin
        WriteLn(StdErr, Format('Error: Invalid --storage ''%s''.', [Val]));
        Exit(False);
      end;
    end
    else if Cur.MatchFlag('--inline-threshold') then
    begin
      if not Cur.NextValue('--inline-threshold', Val) then
        Exit(False);
      if (not TryStrToInt64(Val, N)) or (N < 0) then
      begin
        WriteLn(StdErr, Format('Error: Invalid --inline-threshold ''%s''.', [Val]));
        Exit(False);
      end;
      Parsed.InlineThreshold := SizeUInt(N);
    end
    else if Cur.MatchFlag('--backend') then
    begin
      if not Cur.NextValue('--backend', Val) then
        Exit(False);
      if not ParseEncoderBackend(Val, Parsed.Backend) then
      begin
        WriteLn(StdErr, Format('Error: Invalid --backend ''%s''.', [Val]));
        Exit(False);
      end;
    end
    else if Cur.MatchFlag('--media') then
    begin
      if not Cur.NextValue('--media', Val) then
        Exit(False);
      if not ParseMediaFilter(Val, Parsed.Media) then
      begin
        WriteLn(StdErr, Format('Error: Invalid --media ''%s''.', [Val]));
        Exit(False);
      end;
    end
    else if Cur.MatchFlag('-j', '--jobs') then
    begin
      if not Cur.NextValue('--jobs', Val) then
        Exit(False);
      if (not TryStrToInt64(Val, N)) or (N < 0) then
      begin
        WriteLn(StdErr, Format('Error: Invalid --jobs ''%s''.', [Val]));
        Exit(False);
      end;
      Parsed.Jobs := Cardinal(N);
    end
    else if Cur.IsOption then
    begin
      WriteLn(StdErr, Format('Error: Unknown option ''%s'' for generate.', [Cur.Front]));
      Exit(False);
    end
    else
    begin
      SetLength(Parsed.Targets, Length(Parsed.Targets) + 1);
      Parsed.Targets[High(Parsed.Targets)] := Cur.Take;
    end;
  end;

  if (not Parsed.AllFlag) and (Length(Parsed.Targets) = 0) then
  begin
    WriteLn(StdErr, 'Usage: listremo-thumb generate [<target>...] [--all] [opts]');
    Exit(False);
  end;
  Result := True;
end;

function PickMountedSource(
  const Sources: TThumbSourceFileArray;
  out ChosenPath: string;
  out IsStale: Boolean
): Boolean;
var
  I: SizeInt;
  St: Stat;
begin
  ChosenPath := '';
  IsStale := False;
  for I := 0 to High(Sources) do
  begin
    FillChar(St, SizeOf(St), 0);
    if (fpLStat(PAnsiChar(Sources[I].FullPath), St) = 0) and
       fpS_ISREG(St.st_mode) then
    begin
      if (QWord(St.st_size) = Sources[I].Size) and
         (St.st_mtime = Sources[I].Mtime) then
      begin
        ChosenPath := Sources[I].FullPath;
        Exit(True);
      end
      else
        IsStale := True;
    end;
  end;
  Result := False;
end;

function HandleThumbGenerateCommand(
  var Ctx: TThumbContext;
  const Args: TStringArray
): Integer;
var
  Parsed: TGenerateArgs;
  ActiveBackend: TEncoderBackend;
  ErrMsg: string;
  CatalogDb: TSqliteDatabase;
  Loaded: TCatalogLoadResult;
  Repo: TThumbRepository;
  Existing: TThumbExistingMap;
  Summary: TGenerateSummary;
  Tasks: TGenerateTaskArray;
  TaskCnt, I, J, MissingCnt: SizeInt;
  MissingSizes: TCardinalArray;
  Key: TThumbKey;
  Ex: TThumbExisting;
  ChosenPath: string;
  IsStale, ExistsOk: Boolean;
  PlannedThumbs: SizeUInt;
  Pool: TGenerateWorkerPool;
  Threads: array of TGenerateWorkerThread;
  WorkerCount: Cardinal;
  TempDir: string;
begin
  if not ParseGenerateArgs(Args, Parsed) then
    Exit(1);
  if (not Parsed.DryRun) and (not RequireThumbsWritable(Ctx.DbCtx)) then
    Exit(1);

  if not ResolveBackend(Parsed.Backend, Parsed.Format, ActiveBackend, ErrMsg) then
  begin
    WriteLn(StdErr, 'Error: ', ErrMsg);
    Exit(1);
  end;
  Parsed.Backend := ActiveBackend;

  if not OpenCatalogReadOnly(
    Ctx.CatalogDbPath, Ctx.DbCtx.BusyTimeoutMs, CatalogDb, ErrMsg
  ) then
  begin
    WriteLn(StdErr, 'Error: ', ErrMsg);
    Exit(1);
  end;

  try
    Loaded := LoadMediaCandidates(
      CatalogDb, Parsed.Targets, Parsed.AllFlag, Parsed.UseGlob, Parsed.Media
    );
  finally
    CatalogDb.Free;
  end;

  if Loaded.HadMissingTarget and (Length(Loaded.Candidates) = 0) then
    Exit(1);

  Repo := TThumbRepository.Create(Ctx.DbCtx.Db);
  Existing := Repo.LoadAllExisting;
  try
    Summary := Default(TGenerateSummary);
    Summary.TotalCandidates := Length(Loaded.Candidates);
    Tasks := nil;
    TaskCnt := 0;

    for I := 0 to High(Loaded.Candidates) do
    begin
      MissingSizes := nil;
      MissingCnt := 0;
      for J := 0 to High(Parsed.Sizes) do
      begin
        Key.Sha256 := Loaded.Candidates[I].Sha256;
        Key.MaxSize := Parsed.Sizes[J];
        Key.Format := Parsed.Format;
        ExistsOk := False;
        if (not Parsed.Force) and Existing.TryGetValue(Key.ToMapKey, Ex) then
        begin
          if Ex.StorageKind = skDb then
            ExistsOk := True
          else if (Ex.RelPath <> '') and
                  FileExists(ResolveExternalPath(Ctx.DataDir, Ex.RelPath)) then
            ExistsOk := True;
        end;
        if ExistsOk then
          Inc(Summary.SkippedExisting)
        else
        begin
          SetLength(MissingSizes, MissingCnt + 1);
          MissingSizes[MissingCnt] := Parsed.Sizes[J];
          Inc(MissingCnt);
        end;
      end;

      if MissingCnt = 0 then
        Continue;

      if not PickMountedSource(
        Loaded.Candidates[I].Sources, ChosenPath, IsStale
      ) then
      begin
        if IsStale then
          Inc(Summary.SkippedStale, MissingCnt)
        else
          Inc(Summary.SkippedOffline, MissingCnt);
        Continue;
      end;

      SetLength(Tasks, TaskCnt + 1);
      Tasks[TaskCnt].Sha256 := Loaded.Candidates[I].Sha256;
      Tasks[TaskCnt].SourcePath := ChosenPath;
      Tasks[TaskCnt].IsVideo := IsSupportedVideoName(ChosenPath);
      Tasks[TaskCnt].Sizes := MissingSizes;
      Inc(TaskCnt);
    end;

    if Parsed.DryRun then
    begin
      PlannedThumbs := 0;
      for I := 0 to TaskCnt - 1 do
        Inc(PlannedThumbs, Length(Tasks[I].Sizes));
      if TaskCnt > 0 then
      begin
        WriteLn(Format('Files to generate (%d):', [TaskCnt]));
        for I := 0 to TaskCnt - 1 do
          WriteLn('  ', Tasks[I].SourcePath);
      end;
      WriteLn(Format(
        'Dry run: %d candidate file(s), %d thumbnail(s) to generate, %d already present.',
        [Summary.TotalCandidates, PlannedThumbs, Summary.SkippedExisting]
      ));
      if Loaded.HadMissingTarget then
        Exit(1)
      else
        Exit(0);
    end;

    if TaskCnt = 0 then
    begin
      WriteLn(Format(
        'Up to date: %d candidate file(s), %d thumbnail(s) already present.',
        [Summary.TotalCandidates, Summary.SkippedExisting]
      ));
      if Loaded.HadMissingTarget then
        Exit(1)
      else
        Exit(0);
    end;

    WorkerCount := Parsed.Jobs;
    if WorkerCount = 0 then
      WorkerCount := GetCpuCount;
    if WorkerCount > Cardinal(TaskCnt) then
      WorkerCount := Cardinal(TaskCnt);
    if WorkerCount < 1 then
      WorkerCount := 1;

    TempDir := ResolveExternalPath(
      GetTempDir(False), Format('listremo_thumb_%d', [CurrentProcessId])
    );
    ForceDirectories(TempDir);

    Pool := TGenerateWorkerPool.Create;
    try
      Pool.Ctx := Ctx;
      Pool.Parsed := Parsed;
      Pool.Existing := Existing;
      Pool.Tasks := Tasks;
      Pool.TempDir := TempDir;
      Pool.HasFfprobe := IsExecutableAvailable('ffprobe');
      Pool.Repo := Repo;

      SetLength(Threads, WorkerCount);
      for I := 0 to Integer(WorkerCount) - 1 do
      begin
        Threads[I] := TGenerateWorkerThread.Create(Pool);
        Threads[I].Start;
      end;
      for I := 0 to Integer(WorkerCount) - 1 do
      begin
        Threads[I].WaitFor;
        Threads[I].Free;
      end;
      Pool.FlushLocked;

      if (not Parsed.NoProgress) and IsStdoutTty then
        WriteLn(StdOut);

      Summary.Generated := Pool.GeneratedCnt;
      Summary.Failed := Pool.FailedCnt;

      WriteLn(Format(
        'Done: %d generated, %d existing, %d offline, %d stale, %d failed.',
        [
          Summary.Generated,
          Summary.SkippedExisting,
          Summary.SkippedOffline,
          Summary.SkippedStale,
          Summary.Failed
        ]
      ));
      if Pool.FailedFiles.Count > 0 then
      begin
        WriteLn(StdErr, Format('Failed files (%d):', [Pool.FailedFiles.Count]));
        for I := 0 to Pool.FailedFiles.Count - 1 do
          WriteLn(StdErr, '  ', Pool.FailedFiles[I]);
      end;
    finally
      Pool.Free;
      if DirectoryExists(TempDir) then
        RemoveDir(TempDir);
    end;

    if (Summary.Failed > 0) or Loaded.HadMissingTarget then
      Result := 1
    else
      Result := 0;
  finally
    Existing.Free;
  end;
end;

end.
