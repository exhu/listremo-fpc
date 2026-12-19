unit lrt_cmd_export;

{$mode objfpc}{$H+}

interface

uses
  lr_model, lrt_cli_context;

function HandleThumbExportCommand(
  var Ctx: TThumbContext;
  const Args: TStringArray
): Integer;

implementation

uses
  SysUtils, Classes, lr_args, lrt_model, lrt_storage, lrt_db_repo;

function HandleThumbExportCommand(
  var Ctx: TThumbContext;
  const Args: TStringArray
): Integer;
var
  Cur: TArgCursor;
  Sha256, OutPath, Val, FullPath: string;
  SizeVal: Cardinal;
  Fmt: TThumbFormat;
  PrintPath: Boolean;
  Repo: TThumbRepository;
  Key: TThumbKey;
  Rec: TThumbRecord;
  Bytes: TBytes;
  Fs: TFileStream;
begin
  Sha256 := '';
  OutPath := '';
  SizeVal := DefaultThumbSize;
  Fmt := tfWebp;
  PrintPath := False;

  Cur := TArgCursor.Create(Args);
  while not Cur.Empty do
  begin
    if Cur.MatchFlag('--size') then
    begin
      if not Cur.NextValue('--size', Val) then
        Exit(1);
      if not ParseThumbSize(Val, SizeVal) then
      begin
        WriteLn(StdErr, Format('Error: Invalid --size ''%s''.', [Val]));
        Exit(1);
      end;
    end
    else if Cur.MatchFlag('--format') then
    begin
      if not Cur.NextValue('--format', Val) then
        Exit(1);
      if not ParseThumbFormat(Val, Fmt) then
      begin
        WriteLn(StdErr, Format('Error: Invalid --format ''%s''.', [Val]));
        Exit(1);
      end;
    end
    else if Cur.MatchFlag('-o', '--output') then
    begin
      if not Cur.NextValue('--output', OutPath) then
        Exit(1);
    end
    else if Cur.MatchFlag('--print-path') then
      PrintPath := True
    else if Cur.IsOption then
    begin
      WriteLn(StdErr, Format('Error: Unknown option ''%s'' for export.', [Cur.Front]));
      Exit(1);
    end
    else if Sha256 = '' then
      Sha256 := Cur.Take
    else
    begin
      WriteLn(StdErr, Format('Error: Unexpected argument ''%s''.', [Cur.Front]));
      Exit(1);
    end;
  end;

  if Sha256 = '' then
  begin
    WriteLn(StdErr, 'Usage: listremo-thumb export <sha256> [--size N] [--format fmt] [-o path | --print-path]');
    Exit(1);
  end;

  Repo := TThumbRepository.Create(Ctx.DbCtx.Db);
  Key.Sha256 := Sha256;
  Key.MaxSize := SizeVal;
  Key.Format := Fmt;
  if not Repo.GetThumbnail(Key, Rec) then
  begin
    WriteLn(StdErr, Format(
      'Error: Thumbnail not found for %s (%dpx, %s).',
      [Sha256, SizeVal, ThumbFormatName(Fmt)]
    ));
    Exit(1);
  end;

  if PrintPath then
  begin
    if Rec.StorageKind <> skDir then
    begin
      WriteLn(StdErr, 'Error: Thumbnail is stored inline in thumbs.db (no external path).');
      Exit(1);
    end;
    WriteLn(ResolveExternalPath(Ctx.DataDir, Rec.RelPath));
    Exit(0);
  end;

  if OutPath = '' then
  begin
    WriteLn(StdErr, 'Error: Specify -o/--output <path> or --print-path.');
    Exit(1);
  end;

  if Rec.StorageKind = skDb then
    Bytes := Rec.Data
  else
  begin
    FullPath := ResolveExternalPath(Ctx.DataDir, Rec.RelPath);
    if not FileExists(FullPath) then
    begin
      WriteLn(StdErr, 'Error: External thumbnail file missing: ', FullPath);
      Exit(1);
    end;
    Fs := TFileStream.Create(FullPath, fmOpenRead or fmShareDenyNone);
    try
      SetLength(Bytes, Fs.Size);
      if Fs.Size > 0 then
        Fs.ReadBuffer(Bytes[0], Fs.Size);
    finally
      Fs.Free;
    end;
  end;

  WriteFileAtomic(OutPath, Bytes);
  WriteLn(Format('Exported thumbnail to %s (%d bytes).', [OutPath, Length(Bytes)]));
  Result := 0;
end;

end.
