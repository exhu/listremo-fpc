unit lr_hasher;

{$mode objfpc}{$H+}
{$modeswitch advancedrecords}
{$modeswitch nestedprocvars}

interface

uses
  SysUtils, lr_model;

const
  DefaultHashChunkSize = 1024 * 1024;

type
  TChildRecord = record
    Name: string;
    IsDir: Boolean;
    Sha256: string;
    Size: QWord;
  end;
  TChildRecordArray = array of TChildRecord;

  TDirectoryHashResult = record
    Sha256: string;
    TotalSize: QWord;
  end;

  THashChunkCallback = procedure(BytesHashed, TotalBytes: QWord) is nested;

  TFileHasher = record
  private
    FBuffer: TBytes;
  public
    class function Create(
      ChunkSize: SizeUInt = DefaultHashChunkSize
    ): TFileHasher; static;
    function HashFile(
      const FilePath: string;
      FileSize: QWord;
      OnChunk: THashChunkCallback = nil
    ): string;
  end;

function HashFile(
  const FilePath: string;
  FileSize: QWord;
  OnChunk: THashChunkCallback = nil
): string;
function HashDirectory(var Children: TChildRecordArray): TDirectoryHashResult;

implementation

uses
  Classes, lr_sha256;

function HashFileWithBuffer(
  const FilePath: string;
  FileSize: QWord;
  var Buffer: TBytes;
  OnChunk: THashChunkCallback
): string;
var
  Stream: TFileStream;
  Ctx: TSha256Context;
  BytesRead: LongInt;
  BytesHashed: QWord;
begin
  Stream := TFileStream.Create(FilePath, fmOpenRead or fmShareDenyNone);
  try
    Ctx.Init(False);
    try
      BytesHashed := 0;
      repeat
        BytesRead := Stream.Read(Buffer[0], Length(Buffer));
        if BytesRead > 0 then
        begin
          Ctx.Update(Buffer[0], SizeUInt(BytesRead));
          Inc(BytesHashed, QWord(BytesRead));
          if Assigned(OnChunk) then
            OnChunk(BytesHashed, FileSize);
        end;
      until BytesRead <= 0;
      Result := Ctx.FinalHexLower;
    except
      Ctx.Abort;
      raise;
    end;
  finally
    Stream.Free;
  end;
end;

class function TFileHasher.Create(ChunkSize: SizeUInt): TFileHasher;
begin
  if ChunkSize = 0 then
    ChunkSize := DefaultHashChunkSize;
  SetLength(Result.FBuffer, ChunkSize);
end;

function TFileHasher.HashFile(
  const FilePath: string;
  FileSize: QWord;
  OnChunk: THashChunkCallback
): string;
begin
  if FileSize = 0 then
    Exit(EmptyHash);
  if Length(FBuffer) = 0 then
    SetLength(FBuffer, DefaultHashChunkSize);
  Result := HashFileWithBuffer(FilePath, FileSize, FBuffer, OnChunk);
end;

function HashFile(
  const FilePath: string;
  FileSize: QWord;
  OnChunk: THashChunkCallback
): string;
var
  BufSize: SizeUInt;
  Buf: TBytes;
begin
  if FileSize = 0 then
    Exit(EmptyHash);
  if FileSize < DefaultHashChunkSize then
    BufSize := SizeUInt(FileSize)
  else
    BufSize := DefaultHashChunkSize;
  SetLength(Buf, BufSize);
  Result := HashFileWithBuffer(FilePath, FileSize, Buf, OnChunk);
end;

procedure QuickSortChildren(
  var Arr: TChildRecordArray;
  L, R: SizeInt
);
var
  I, J: SizeInt;
  Pivot: string;
  Tmp: TChildRecord;
begin
  I := L;
  J := R;
  Pivot := Arr[(L + R) div 2].Name;
  repeat
    while CompareStr(Arr[I].Name, Pivot) < 0 do
      Inc(I);
    while CompareStr(Arr[J].Name, Pivot) > 0 do
      Dec(J);
    if I <= J then
    begin
      if I <> J then
      begin
        Tmp := Arr[I];
        Arr[I] := Arr[J];
        Arr[J] := Tmp;
      end;
      Inc(I);
      Dec(J);
    end;
  until I > J;
  if L < J then
    QuickSortChildren(Arr, L, J);
  if I < R then
    QuickSortChildren(Arr, I, R);
end;

function HashDirectory(var Children: TChildRecordArray): TDirectoryHashResult;
var
  Ctx: TSha256Context;
  I: SizeInt;
begin
  if Length(Children) = 0 then
  begin
    Result.Sha256 := EmptyHash;
    Result.TotalSize := 0;
    Exit;
  end;

  if Length(Children) > 1 then
    QuickSortChildren(Children, 0, High(Children));

  Result.TotalSize := 0;
  Ctx.Init(False);
  try
    for I := 0 to High(Children) do
    begin
      Inc(Result.TotalSize, Children[I].Size);
      if Children[I].IsDir then
        Ctx.UpdateString('D:')
      else
        Ctx.UpdateString('F:');
      Ctx.UpdateString(Children[I].Name);
      Ctx.UpdateString(':');
      Ctx.UpdateString(Children[I].Sha256);
      Ctx.UpdateString(#10);
    end;
    Result.Sha256 := Ctx.FinalHexLower;
  except
    Ctx.Abort;
    raise;
  end;
end;

end.
