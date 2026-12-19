unit lrt_encoder;

{$mode objfpc}{$H+}

interface

uses
  SysUtils, lr_model, lrt_model;

type
  TEncodeRequest = record
    Backend: TEncoderBackend;
    SrcPath: string;
    Format: TThumbFormat;
    MaxSize: Cardinal;
    Quality: Cardinal;
    TempDir: string;
    IsVideo: Boolean;
    SeekSeconds: Double;
  end;

  TEncodedThumbnail = record
    Data: TBytes;
    Width: Cardinal;
    Height: Cardinal;
  end;

function IsExecutableAvailable(const Name: string): Boolean;
function ResolveBackend(
  Requested: TEncoderBackend;
  Fmt: TThumbFormat;
  out Resolved: TEncoderBackend;
  out ErrMsg: string
): Boolean;
function ProbeVideoDuration(const SrcPath: string): Double;
function ComputeVideoSeekSeconds(DurationSeconds: Double): Double;
function BuildFfmpegArgs(
  const SrcPath, DstPath: string;
  Fmt: TThumbFormat;
  MaxSize, Quality: Cardinal
): TStringArray;
function BuildFfmpegVideoArgs(
  const SrcPath, DstPath: string;
  Fmt: TThumbFormat;
  MaxSize, Quality: Cardinal;
  SeekSeconds: Double
): TStringArray;
function BuildFfmpegVideoFallbackArgs(
  const SrcPath, DstPath: string;
  Fmt: TThumbFormat;
  MaxSize, Quality: Cardinal
): TStringArray;
function EncodeThumbnail(const Req: TEncodeRequest): TEncodedThumbnail;

implementation

uses
  Classes, Math, Process, lr_os, lrt_dimensions, lrt_storage;

var
  InvariantFmt: TFormatSettings;
  TempSeqLock: TRTLCriticalSection;
  TempSeq: QWord = 0;

function NextTempSeq: QWord;
begin
  EnterCriticalSection(TempSeqLock);
  try
    Inc(TempSeq);
    Result := TempSeq;
  finally
    LeaveCriticalSection(TempSeqLock);
  end;
end;

function ClampUInt(Val, Lo, Hi: Cardinal): Cardinal; inline;
begin
  if Val < Lo then
    Exit(Lo);
  if Val > Hi then
    Exit(Hi);
  Result := Val;
end;

function IsExecutableAvailable(const Name: string): Boolean;
var
  PathEnv: string;
  Dirs: TStringArray;
  I: SizeInt;
  Cand: string;
begin
  PathEnv := GetEnvironmentVariable('PATH');
  Dirs := PathEnv.Split([':']);
  for I := 0 to High(Dirs) do
  begin
    if Dirs[I] = '' then
      Continue;
    Cand := ResolveExternalPath(Dirs[I], Name);
    if FileExists(Cand) and (not DirectoryExists(Cand)) then
      Exit(True);
  end;
  Result := False;
end;

function ResolveBackend(
  Requested: TEncoderBackend;
  Fmt: TThumbFormat;
  out Resolved: TEncoderBackend;
  out ErrMsg: string
): Boolean;
begin
  ErrMsg := '';
  if not IsExecutableAvailable('ffmpeg') then
  begin
    ErrMsg := 'Required encoder ''ffmpeg'' was not found on PATH.';
    Resolved := ebFfmpeg;
    Exit(False);
  end;
  Resolved := ebFfmpeg;
  Result := True;
end;

function RunProcessCapture(
  const Exe: string;
  const Args: TStringArray;
  out OutputText: string
): Integer;
var
  P: TProcess;
  Buf: array[0..4095] of Byte;
  Mem: TMemoryStream;
  I: SizeInt;
  N: LongInt;
begin
  OutputText := '';
  P := TProcess.Create(nil);
  Mem := TMemoryStream.Create;
  try
    P.Executable := Exe;
    for I := 0 to High(Args) do
      P.Parameters.Add(Args[I]);
    P.Options := [poUsePipes, poStderrToOutPut, poNoConsole];
    P.Execute;
    while P.Running or (P.Output.NumBytesAvailable > 0) do
    begin
      if P.Output.NumBytesAvailable > 0 then
      begin
        N := P.Output.Read(Buf[0], SizeOf(Buf));
        if N > 0 then
          Mem.WriteBuffer(Buf[0], N);
      end
      else
        Sleep(5);
    end;
    repeat
      N := P.Output.Read(Buf[0], SizeOf(Buf));
      if N > 0 then
        Mem.WriteBuffer(Buf[0], N);
    until N <= 0;
    P.WaitOnExit;
    Result := P.ExitStatus;
    if Mem.Size > 0 then
    begin
      SetLength(OutputText, Mem.Size);
      Mem.Position := 0;
      Mem.ReadBuffer(OutputText[1], Mem.Size);
    end;
  finally
    Mem.Free;
    P.Free;
  end;
end;

function ProbeVideoDuration(const SrcPath: string): Double;
var
  Args: TStringArray;
  OutText: string;
  Status: Integer;
  Dur: Double;
begin
  Result := 0.0;
  Args := TStringArray.Create(
    '-v', 'error',
    '-show_entries', 'format=duration',
    '-of', 'default=noprint_wrappers=1:nokey=1',
    SrcPath
  );
  try
    Status := RunProcessCapture('ffprobe', Args, OutText);
    if Status <> 0 then
      Exit(0.0);
    OutText := Trim(OutText);
    if OutText = '' then
      Exit(0.0);
    if TryStrToFloat(OutText, Dur, InvariantFmt) and
       (not IsNan(Dur)) and (not IsInfinite(Dur)) and (Dur > 0.0) then
      Result := Dur;
  except
    Result := 0.0;
  end;
end;

function ComputeVideoSeekSeconds(DurationSeconds: Double): Double;
begin
  if IsNan(DurationSeconds) or IsInfinite(DurationSeconds) or
     (DurationSeconds < 1.0) then
    Exit(0.0);
  Result := DurationSeconds * 0.10;
end;

function JxlDistanceFromQuality(Quality: Cardinal): Double;
var
  Raw: Double;
begin
  if Quality >= 100 then
    Exit(0.0);
  if Quality >= 30 then
    Raw := 0.1 + Double(100 - Quality) * 0.09
  else
    Raw := 6.4 + Double(30 - Quality) * 0.25;
  if Raw < 0.0 then
    Exit(0.0);
  if Raw > 15.0 then
    Exit(15.0);
  Result := Raw;
end;

procedure AppendArgs(var Dest: TStringArray; const Extra: array of string);
var
  OldLen, I: SizeInt;
begin
  OldLen := Length(Dest);
  SetLength(Dest, OldLen + Length(Extra));
  for I := 0 to High(Extra) do
    Dest[OldLen + I] := Extra[I];
end;

procedure AppendFfmpegCodecArgs(
  var Args: TStringArray;
  Fmt: TThumbFormat;
  Quality: Cardinal
);
var
  QScale: Cardinal;
  Dist: Double;
begin
  case Fmt of
    tfWebp:
      AppendArgs(Args, ['-c:v', 'libwebp', '-quality', IntToStr(Quality), '-f', 'webp']);
    tfJpeg:
      begin
        QScale := 2 + ((100 - Quality) * 29) div 99;
        AppendArgs(Args, ['-c:v', 'mjpeg', '-q:v', IntToStr(QScale), '-f', 'image2']);
      end;
    tfPng:
      AppendArgs(Args, ['-c:v', 'png', '-compression_level', '6', '-f', 'image2']);
    tfJxl:
      begin
        Dist := JxlDistanceFromQuality(Quality);
        AppendArgs(Args, [
          '-c:v', 'libjxl',
          '-distance', Format('%.2f', [Dist], InvariantFmt),
          '-f', 'image2'
        ]);
      end;
  end;
end;

function BuildVideoScaleFilter(MaxSize: Cardinal): string;
begin
  Result := Format(
    'scale=''min(%d,iw*sar)'':''min(%d,ih)'':' +
    'force_original_aspect_ratio=decrease,setsar=1',
    [MaxSize, MaxSize]
  );
end;

function BuildFfmpegArgs(
  const SrcPath, DstPath: string;
  Fmt: TThumbFormat;
  MaxSize, Quality: Cardinal
): TStringArray;
var
  Q: Cardinal;
  Scale: string;
begin
  Result := nil;
  Q := ClampUInt(Quality, 1, 100);
  Scale := Format(
    'scale=''min(%d,iw)'':''min(%d,ih)'':force_original_aspect_ratio=decrease',
    [MaxSize, MaxSize]
  );
  AppendArgs(Result, [
    '-y', '-nostdin', '-v', 'error',
    '-threads', '1',
    '-i', SrcPath,
    '-frames:v', '1',
    '-map_metadata', '-1',
    '-filter_threads', '1',
    '-vf', Scale
  ]);
  AppendFfmpegCodecArgs(Result, Fmt, Q);
  AppendArgs(Result, [DstPath]);
end;

function BuildFfmpegVideoArgs(
  const SrcPath, DstPath: string;
  Fmt: TThumbFormat;
  MaxSize, Quality: Cardinal;
  SeekSeconds: Double
): TStringArray;
var
  Q: Cardinal;
  Vf: string;
begin
  Result := nil;
  Q := ClampUInt(Quality, 1, 100);
  Vf := BuildVideoScaleFilter(MaxSize) + ',thumbnail=30';
  AppendArgs(Result, ['-y', '-nostdin', '-v', 'error', '-threads', '1']);
  if (not IsNan(SeekSeconds)) and (not IsInfinite(SeekSeconds)) and
     (SeekSeconds > 0.0) then
    AppendArgs(Result, ['-ss', Format('%.3f', [SeekSeconds], InvariantFmt)]);
  AppendArgs(Result, [
    '-i', SrcPath,
    '-map', '0:V:0',
    '-an', '-sn', '-dn',
    '-frames:v', '1',
    '-map_metadata', '-1',
    '-filter_threads', '1',
    '-vf', Vf
  ]);
  AppendFfmpegCodecArgs(Result, Fmt, Q);
  AppendArgs(Result, [DstPath]);
end;

function BuildFfmpegVideoFallbackArgs(
  const SrcPath, DstPath: string;
  Fmt: TThumbFormat;
  MaxSize, Quality: Cardinal
): TStringArray;
var
  Q: Cardinal;
  Vf: string;
begin
  Result := nil;
  Q := ClampUInt(Quality, 1, 100);
  Vf := BuildVideoScaleFilter(MaxSize);
  AppendArgs(Result, [
    '-y', '-nostdin', '-v', 'error',
    '-threads', '1',
    '-i', SrcPath,
    '-an', '-sn', '-dn',
    '-frames:v', '1',
    '-map_metadata', '-1',
    '-filter_threads', '1',
    '-vf', Vf
  ]);
  AppendFfmpegCodecArgs(Result, Fmt, Q);
  AppendArgs(Result, [DstPath]);
end;

function RunFfmpeg(
  const Args: TStringArray;
  const TmpPath: string;
  out ErrMsg: string
): Boolean;
var
  Status: Integer;
  OutText: string;
begin
  ErrMsg := '';
  Status := RunProcessCapture('ffmpeg', Args, OutText);
  if (Status = 0) and FileExists(TmpPath) and (SafeFileSize(TmpPath) > 0) then
    Exit(True);
  OutText := Trim(OutText);
  if Status <> 0 then
  begin
    if OutText <> '' then
      ErrMsg := Format('ffmpeg exited with %d: %s', [Status, OutText])
    else
      ErrMsg := Format('ffmpeg exited with %d', [Status]);
  end
  else
    ErrMsg := 'ffmpeg produced no output frame';
  Result := False;
end;

function ReadAllBytes(const Path: string): TBytes;
var
  Fs: TFileStream;
begin
  Result := nil;
  Fs := TFileStream.Create(Path, fmOpenRead or fmShareDenyNone);
  try
    SetLength(Result, Fs.Size);
    if Fs.Size > 0 then
      Fs.ReadBuffer(Result[0], Fs.Size);
  finally
    Fs.Free;
  end;
end;

function EncodeThumbnail(const Req: TEncodeRequest): TEncodedThumbnail;
var
  TmpDir, TmpPath, ErrMsg: string;
  Args: TStringArray;
  Ok: Boolean;
  Dims: TImageDimensions;
begin
  Assert(Req.SrcPath <> '', 'SrcPath cannot be empty');
  Assert(Req.MaxSize > 0, 'MaxSize must be positive');

  TmpDir := Req.TempDir;
  if TmpDir = '' then
    TmpDir := GetTempDir(False);
  if not DirectoryExists(TmpDir) then
    ForceDirectories(TmpDir);

  TmpPath := ResolveExternalPath(
    TmpDir,
    Format('lrt_%d_%d.%s', [
      CurrentProcessId, NextTempSeq, FormatExtension(Req.Format)
    ])
  );

  try
    if Req.IsVideo then
    begin
      Args := BuildFfmpegVideoArgs(
        Req.SrcPath, TmpPath, Req.Format, Req.MaxSize, Req.Quality,
        Req.SeekSeconds
      );
      Ok := RunFfmpeg(Args, TmpPath, ErrMsg);
      if not Ok then
      begin
        if FileExists(TmpPath) then
          DeleteFile(TmpPath);
        Args := BuildFfmpegVideoFallbackArgs(
          Req.SrcPath, TmpPath, Req.Format, Req.MaxSize, Req.Quality
        );
        Ok := RunFfmpeg(Args, TmpPath, ErrMsg);
      end;
    end
    else
    begin
      Args := BuildFfmpegArgs(
        Req.SrcPath, TmpPath, Req.Format, Req.MaxSize, Req.Quality
      );
      Ok := RunFfmpeg(Args, TmpPath, ErrMsg);
    end;

    if not Ok then
      raise Exception.Create(ErrMsg);

    Result.Data := ReadAllBytes(TmpPath);
    Dims := ParseImageDimensions(Result.Data, Req.Format);
    Result.Width := Dims.Width;
    Result.Height := Dims.Height;
  finally
    if FileExists(TmpPath) then
      DeleteFile(TmpPath);
  end;
end;

initialization
  InvariantFmt := DefaultFormatSettings;
  InvariantFmt.DecimalSeparator := '.';
  InitCriticalSection(TempSeqLock);

finalization
  DoneCriticalSection(TempSeqLock);

end.
