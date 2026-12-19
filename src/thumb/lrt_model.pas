unit lrt_model;

{$mode objfpc}{$H+}
{$modeswitch advancedrecords}

interface

uses
  SysUtils, lr_model;

const
  DefaultThumbSize = 256;
  DefaultThumbQuality = 80;
  DefaultInlineThreshold = 100 * 1024;
  DefaultBatchSize = 16;

type
  TThumbFormat = (tfWebp, tfJpeg, tfPng, tfJxl);
  TStorageMode = (smDb, smDir, smMixed);
  TStorageKind = (skDb, skDir);
  TStorageFilter = (sfAll, sfDb, sfDir);
  TEncoderBackend = (ebAuto, ebFfmpeg);
  TMediaFilter = (mfAll, mfImage, mfVideo);

  TCardinalArray = array of Cardinal;
  TThumbFormatArray = array of TThumbFormat;

  TThumbKey = record
    Sha256: string;
    MaxSize: Cardinal;
    Format: TThumbFormat;
    function ToMapKey: string;
  end;

  TThumbExisting = record
    Key: TThumbKey;
    StorageKind: TStorageKind;
    RelPath: string;
  end;

  TThumbRecord = record
    Sha256: string;
    MaxSize: Cardinal;
    Format: TThumbFormat;
    Width: Cardinal;
    Height: Cardinal;
    ByteSize: QWord;
    Quality: Cardinal;
    StorageKind: TStorageKind;
    RelPath: string;
    Data: TBytes;
    CreatedAt: Int64;
  end;
  TThumbRecordArray = array of TThumbRecord;

  TThumbSourceFile = record
    FullPath: string;
    Size: QWord;
    Mtime: Int64;
  end;
  TThumbSourceFileArray = array of TThumbSourceFile;

  TThumbCandidate = record
    Sha256: string;
    Sources: TThumbSourceFileArray;
  end;
  TThumbCandidateArray = array of TThumbCandidate;

  TThumbStatsRow = record
    MaxSize: Cardinal;
    Format: TThumbFormat;
    StorageKind: TStorageKind;
    Count: QWord;
    TotalBytes: QWord;
  end;
  TThumbStatsRowArray = array of TThumbStatsRow;

  TThumbStats = record
    Rows: TThumbStatsRowArray;
    TotalCount: QWord;
    DbCount: QWord;
    DbBytes: QWord;
    DirCount: QWord;
    DirBytes: QWord;
  end;

  TGenerateSummary = record
    TotalCandidates: SizeUInt;
    Generated: SizeUInt;
    SkippedExisting: SizeUInt;
    SkippedOffline: SizeUInt;
    SkippedStale: SizeUInt;
    Failed: SizeUInt;
    FailedFiles: TStringArray;
  end;

  TPruneSummary = record
    RemovedRows: SizeUInt;
    RemovedFiles: SizeUInt;
    MissingFiles: SizeUInt;
    RemovedOrphans: SizeUInt;
    RemovedDirs: SizeUInt;
    FreedBytes: QWord;
  end;

  TThumbDeleteFilter = record
    Sizes: TCardinalArray;
    Formats: TThumbFormatArray;
    Storage: TStorageFilter;
  end;

  TThumbDeletePlan = record
    DbCount: QWord;
    DbBytes: QWord;
    DirCount: QWord;
    DirBytes: QWord;
    function TotalCount: QWord;
  end;

  TThumbDeleteResult = record
    RemovedRows: QWord;
    ExternalRelPaths: TStringArray;
  end;

function ThumbFormatName(Fmt: TThumbFormat): string;
function FormatExtension(Fmt: TThumbFormat): string;
function StorageKindName(Kind: TStorageKind): string;
function ParseThumbFormat(const Raw: string; out Parsed: TThumbFormat): Boolean;
function ParseStorageKind(const Raw: string; out Parsed: TStorageKind): Boolean;
function ParseStorageMode(const Raw: string; out Parsed: TStorageMode): Boolean;
function ParseStorageFilter(
  const Raw: string;
  out Parsed: TStorageFilter
): Boolean;
function ParseEncoderBackend(
  const Raw: string;
  out Parsed: TEncoderBackend
): Boolean;
function ParseMediaFilter(const Raw: string; out Parsed: TMediaFilter): Boolean;
function ParseThumbSize(const Raw: string; out Parsed: Cardinal): Boolean;
function ParseSizesList(
  const Raw: string;
  out Sizes: TCardinalArray;
  out ErrMsg: string
): Boolean;
function IsSupportedImageName(const FileName: string): Boolean;
function IsSupportedVideoName(const FileName: string): Boolean;
function IsSupportedMediaName(
  const FileName: string;
  Filter: TMediaFilter = mfAll
): Boolean;

implementation

function TThumbKey.ToMapKey: string;
begin
  Result := Sha256 + '|' + IntToStr(MaxSize) + '|' + ThumbFormatName(Format);
end;

function TThumbDeletePlan.TotalCount: QWord;
begin
  Result := DbCount + DirCount;
end;

function ThumbFormatName(Fmt: TThumbFormat): string;
begin
  case Fmt of
    tfWebp: Result := 'webp';
    tfJpeg: Result := 'jpeg';
    tfPng:  Result := 'png';
    tfJxl:  Result := 'jxl';
  end;
end;

function FormatExtension(Fmt: TThumbFormat): string;
begin
  case Fmt of
    tfWebp: Result := 'webp';
    tfJpeg: Result := 'jpg';
    tfPng:  Result := 'png';
    tfJxl:  Result := 'jxl';
  end;
end;

function StorageKindName(Kind: TStorageKind): string;
begin
  case Kind of
    skDb:  Result := 'db';
    skDir: Result := 'dir';
  end;
end;

function ParseThumbFormat(const Raw: string; out Parsed: TThumbFormat): Boolean;
var
  Low: string;
begin
  Low := LowerCase(Trim(Raw));
  if Low = 'webp' then
  begin
    Parsed := tfWebp;
    Exit(True);
  end;
  if (Low = 'jpeg') or (Low = 'jpg') then
  begin
    Parsed := tfJpeg;
    Exit(True);
  end;
  if Low = 'png' then
  begin
    Parsed := tfPng;
    Exit(True);
  end;
  if (Low = 'jxl') or (Low = 'jpeg-xl') or (Low = 'jpegxl') then
  begin
    Parsed := tfJxl;
    Exit(True);
  end;
  Parsed := tfWebp;
  Result := False;
end;

function ParseStorageKind(const Raw: string; out Parsed: TStorageKind): Boolean;
begin
  if Raw = 'db' then
  begin
    Parsed := skDb;
    Exit(True);
  end;
  if Raw = 'dir' then
  begin
    Parsed := skDir;
    Exit(True);
  end;
  Parsed := skDb;
  Result := False;
end;

function ParseStorageMode(const Raw: string; out Parsed: TStorageMode): Boolean;
var
  Low: string;
begin
  Low := LowerCase(Trim(Raw));
  if Low = 'db' then
  begin
    Parsed := smDb;
    Exit(True);
  end;
  if Low = 'dir' then
  begin
    Parsed := smDir;
    Exit(True);
  end;
  if Low = 'mixed' then
  begin
    Parsed := smMixed;
    Exit(True);
  end;
  Parsed := smMixed;
  Result := False;
end;

function ParseStorageFilter(
  const Raw: string;
  out Parsed: TStorageFilter
): Boolean;
var
  Low: string;
begin
  Low := LowerCase(Trim(Raw));
  if Low = 'all' then
  begin
    Parsed := sfAll;
    Exit(True);
  end;
  if Low = 'db' then
  begin
    Parsed := sfDb;
    Exit(True);
  end;
  if Low = 'dir' then
  begin
    Parsed := sfDir;
    Exit(True);
  end;
  Parsed := sfAll;
  Result := False;
end;

function ParseEncoderBackend(
  const Raw: string;
  out Parsed: TEncoderBackend
): Boolean;
var
  Low: string;
begin
  Low := LowerCase(Trim(Raw));
  if Low = 'auto' then
  begin
    Parsed := ebAuto;
    Exit(True);
  end;
  if Low = 'ffmpeg' then
  begin
    Parsed := ebFfmpeg;
    Exit(True);
  end;
  Parsed := ebAuto;
  Result := False;
end;

function ParseMediaFilter(const Raw: string; out Parsed: TMediaFilter): Boolean;
var
  Low: string;
begin
  Low := LowerCase(Trim(Raw));
  if Low = 'all' then
  begin
    Parsed := mfAll;
    Exit(True);
  end;
  if Low = 'image' then
  begin
    Parsed := mfImage;
    Exit(True);
  end;
  if Low = 'video' then
  begin
    Parsed := mfVideo;
    Exit(True);
  end;
  Parsed := mfAll;
  Result := False;
end;

function ParseThumbSize(const Raw: string; out Parsed: Cardinal): Boolean;
var
  Low: string;
  Val: Int64;
begin
  Low := LowerCase(Trim(Raw));
  if Low = 'tiny' then
  begin
    Parsed := 64;
    Exit(True);
  end;
  if Low = 'normal' then
  begin
    Parsed := 128;
    Exit(True);
  end;
  if Low = 'large' then
  begin
    Parsed := 256;
    Exit(True);
  end;
  if Low = 'xlarge' then
  begin
    Parsed := 512;
    Exit(True);
  end;
  if Low = 'xxlarge' then
  begin
    Parsed := 1024;
    Exit(True);
  end;
  if TryStrToInt64(Low, Val) and (Val >= 1) and (Val <= 16384) then
  begin
    Parsed := Cardinal(Val);
    Exit(True);
  end;
  Parsed := 0;
  Result := False;
end;

function ParseSizesList(
  const Raw: string;
  out Sizes: TCardinalArray;
  out ErrMsg: string
): Boolean;
var
  Parts: TStringArray;
  I, J, Cnt: SizeInt;
  Val: Cardinal;
  Dup: Boolean;
  Tmp: Cardinal;
begin
  Sizes := nil;
  ErrMsg := '';
  Parts := Raw.Split([',']);
  Cnt := 0;
  SetLength(Sizes, Length(Parts));
  for I := 0 to High(Parts) do
  begin
    if Trim(Parts[I]) = '' then
      Continue;
    if not ParseThumbSize(Parts[I], Val) then
    begin
      ErrMsg := Format(
        'Invalid thumbnail size ''%s''. Use 1-16384 or preset ' +
        '(tiny, normal, large, xlarge, xxlarge).',
        [Trim(Parts[I])]
      );
      Sizes := nil;
      Exit(False);
    end;
    Dup := False;
    for J := 0 to Cnt - 1 do
      if Sizes[J] = Val then
      begin
        Dup := True;
        Break;
      end;
    if not Dup then
    begin
      Sizes[Cnt] := Val;
      Inc(Cnt);
    end;
  end;
  if Cnt = 0 then
  begin
    ErrMsg := 'At least one thumbnail size must be specified.';
    Sizes := nil;
    Exit(False);
  end;
  SetLength(Sizes, Cnt);
  for I := 0 to Cnt - 2 do
    for J := I + 1 to Cnt - 1 do
      if Sizes[J] < Sizes[I] then
      begin
        Tmp := Sizes[I];
        Sizes[I] := Sizes[J];
        Sizes[J] := Tmp;
      end;
  Result := True;
end;

function LowerExt(const FileName: string): string;
var
  DotIdx: SizeInt;
begin
  DotIdx := LastDelimiter('.', FileName);
  if (DotIdx <= 0) or (DotIdx = Length(FileName)) then
    Exit('');
  Result := LowerCase(Copy(FileName, DotIdx, MaxInt));
end;

function IsSupportedImageName(const FileName: string): Boolean;
var
  Ext: string;
begin
  Ext := LowerExt(FileName);
  Result := (Ext = '.jpg') or (Ext = '.jpeg') or (Ext = '.jpe') or
            (Ext = '.png') or (Ext = '.webp') or (Ext = '.jxl');
end;

function IsSupportedVideoName(const FileName: string): Boolean;
var
  Ext: string;
begin
  Ext := LowerExt(FileName);
  Result := (Ext = '.mp4') or (Ext = '.m4v') or (Ext = '.mov') or
            (Ext = '.webm') or (Ext = '.mkv') or (Ext = '.avi') or
            (Ext = '.mpg') or (Ext = '.mpeg') or (Ext = '.wmv') or
            (Ext = '.flv') or (Ext = '.ts') or (Ext = '.m2ts') or
            (Ext = '.mts') or (Ext = '.3gp') or (Ext = '.ogv') or
            (Ext = '.vob') or (Ext = '.gif');
end;

function IsSupportedMediaName(
  const FileName: string;
  Filter: TMediaFilter
): Boolean;
begin
  case Filter of
    mfImage: Result := IsSupportedImageName(FileName);
    mfVideo: Result := IsSupportedVideoName(FileName);
  else
    Result := IsSupportedImageName(FileName) or IsSupportedVideoName(FileName);
  end;
end;

end.
