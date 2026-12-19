unit lr_out_thumbs;

{$mode objfpc}{$H+}

interface

uses
  SysUtils, Generics.Collections,
  lr_sqlite, lr_out_options, lrt_model, lrt_db_repo;

type
  TExportedThumb = record
    Href: string;
    Width: Cardinal;
    Height: Cardinal;
  end;

  TThumbCacheEntry = record
    Found: Boolean;
    Thumb: TExportedThumb;
  end;

  TThumbCacheMap = specialize TDictionary<string, TThumbCacheEntry>;

  THtmlThumbExporter = class
  private
    FDb: TSqliteDatabase;
    FOpts: TOutputThumbOptions;
    FExportDir: string;
    FExportDirHref: string;
    FAvailableHashes: TStringBoolMap;
    FCache: TThumbCacheMap;
    FCount: SizeUInt;
    function ReadThumbBytes(const Rec: TThumbRecord; out Data: TBytes): Boolean;
    function ExportAndCache(
      const Sha256: string;
      out Res: TExportedThumb
    ): Boolean;
  public
    class function Open(
      const Opts: TOutputThumbOptions;
      const HtmlOutputPath: string;
      out Exporter: THtmlThumbExporter;
      out ErrMsg: string
    ): Boolean;
    destructor Destroy; override;
    function TryExport(const Sha256: string; out Res: TExportedThumb): Boolean;
    property ExportedCount: SizeUInt read FCount;
    property ExportDirectory: string read FExportDir;
  end;

function ResolveHtmlThumbDir(const HtmlOutputPath: string): string;
function UrlEncodeComponent(const S: string): string;

implementation

uses
  Classes, lr_version, lr_model, lrt_db_conn, lrt_storage;

function ResolveHtmlThumbDir(const HtmlOutputPath: string): string;
begin
  Result := ChangeFileExt(HtmlOutputPath, '') + '_img';
end;

function UrlEncodeComponent(const S: string): string;
const
  Hex: array[0..15] of Char = '0123456789ABCDEF';
var
  I: SizeInt;
  B: Byte;
begin
  Result := '';
  for I := 1 to Length(S) do
  begin
    B := Byte(S[I]);
    if ((B >= Ord('A')) and (B <= Ord('Z'))) or
       ((B >= Ord('a')) and (B <= Ord('z'))) or
       ((B >= Ord('0')) and (B <= Ord('9'))) or
       (B = Ord('-')) or (B = Ord('_')) or
       (B = Ord('.')) or (B = Ord('~')) then
      Result := Result + Char(B)
    else
      Result := Result + '%' + Hex[B shr 4] + Hex[B and $0F];
  end;
end;

class function THtmlThumbExporter.Open(
  const Opts: TOutputThumbOptions;
  const HtmlOutputPath: string;
  out Exporter: THtmlThumbExporter;
  out ErrMsg: string
): Boolean;
var
  Db: TSqliteDatabase;
  DbVer: Integer;
  Repo: TThumbRepository;
  Filter: TThumbQuery;
  Hashes: TStringBoolMap;
  ExpDir: string;
begin
  Exporter := nil;
  if not OpenThumbsDatabaseReadOnly(
    Opts.ThumbsDbPath, Opts.BusyTimeoutMs, Db, DbVer, ErrMsg
  ) then
    Exit(False);

  if DbVer <> ThumbSchemaVersion then
    WriteLn(StdErr, Format(
      'Warning: Thumbnail DB schema version (%d) differs from expected (%d).',
      [DbVer, ThumbSchemaVersion]
    ));

  try
    ExpDir := ResolveHtmlThumbDir(HtmlOutputPath);
    Repo := TThumbRepository.Create(Db);
    Filter := Default(TThumbQuery);
    Filter.MaxSize := Opts.Size;
    Filter.HasSize := Opts.HasSize;
    Filter.Format := Opts.Format;
    Filter.HasFormat := Opts.HasFormat;
    Hashes := Repo.LoadMatchingHashes(Filter);

    Exporter := THtmlThumbExporter.Create;
    Exporter.FDb := Db;
    Exporter.FOpts := Opts;
    Exporter.FExportDir := ExpDir;
    Exporter.FExportDirHref := UrlEncodeComponent(ExtractFileName(ExpDir));
    Exporter.FAvailableHashes := Hashes;
    Exporter.FCache := TThumbCacheMap.Create;
    Exporter.FCount := 0;
    Result := True;
  except
    on E: Exception do
    begin
      Db.Free;
      ErrMsg := E.Message;
      Result := False;
    end;
  end;
end;

destructor THtmlThumbExporter.Destroy;
begin
  FCache.Free;
  FAvailableHashes.Free;
  FDb.Free;
  inherited Destroy;
end;

function THtmlThumbExporter.ReadThumbBytes(
  const Rec: TThumbRecord;
  out Data: TBytes
): Boolean;
var
  FullPath: string;
  Fs: TFileStream;
begin
  Data := nil;
  if Rec.StorageKind = skDb then
  begin
    Data := Rec.Data;
    Exit(Length(Data) > 0);
  end;
  FullPath := ResolveExternalPath(FOpts.DataDir, Rec.RelPath);
  if not FileExists(FullPath) then
    Exit(False);
  try
    Fs := TFileStream.Create(FullPath, fmOpenRead or fmShareDenyNone);
    try
      SetLength(Data, Fs.Size);
      if Fs.Size > 0 then
        Fs.ReadBuffer(Data[0], Fs.Size);
      Result := True;
    finally
      Fs.Free;
    end;
  except
    Data := nil;
    Result := False;
  end;
end;

function THtmlThumbExporter.ExportAndCache(
  const Sha256: string;
  out Res: TExportedThumb
): Boolean;
var
  Repo: TThumbRepository;
  Query: TThumbQuery;
  Rec: TThumbRecord;
  Bytes: TBytes;
  FileName, DestPath: string;
  Entry: TThumbCacheEntry;
begin
  Res := Default(TExportedThumb);
  Entry := Default(TThumbCacheEntry);
  Repo := TThumbRepository.Create(FDb);
  Query := Default(TThumbQuery);
  Query.Sha256 := Sha256;
  Query.MaxSize := FOpts.Size;
  Query.HasSize := FOpts.HasSize;
  Query.Format := FOpts.Format;
  Query.HasFormat := FOpts.HasFormat;

  if (not Repo.FindBestThumbnail(Query, Rec)) or
     (not ReadThumbBytes(Rec, Bytes)) then
  begin
    Entry.Found := False;
    FCache.AddOrSetValue(Sha256, Entry);
    Exit(False);
  end;

  FileName := Sha256 + '.' + FormatExtension(Rec.Format);
  DestPath := ResolveExternalPath(FExportDir, FileName);
  WriteFileAtomic(DestPath, Bytes);

  Res.Href := FExportDirHref + '/' + FileName;
  Res.Width := Rec.Width;
  Res.Height := Rec.Height;
  Entry.Found := True;
  Entry.Thumb := Res;
  FCache.AddOrSetValue(Sha256, Entry);
  Inc(FCount);
  Result := True;
end;

function THtmlThumbExporter.TryExport(
  const Sha256: string;
  out Res: TExportedThumb
): Boolean;
var
  Cached: TThumbCacheEntry;
  Dummy: Boolean;
begin
  Res := Default(TExportedThumb);
  if (Sha256 = '') or (Sha256 = EmptyHash) then
    Exit(False);
  if FCache.TryGetValue(Sha256, Cached) then
  begin
    Res := Cached.Thumb;
    Exit(Cached.Found);
  end;
  if not FAvailableHashes.TryGetValue(Sha256, Dummy) then
  begin
    Cached.Found := False;
    Cached.Thumb := Default(TExportedThumb);
    FCache.AddOrSetValue(Sha256, Cached);
    Exit(False);
  end;
  Result := ExportAndCache(Sha256, Res);
end;

end.
