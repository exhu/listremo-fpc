unit lr_config;

{$mode objfpc}{$H+}

interface

function ResolveDbPath(const CliDb: string = ''): string;
function ResolveThumbsDbPath(const CliDb: string = ''): string;
function ResolveThumbsDataDir(
  const ThumbsDbPath: string;
  const CliDir: string = ''
): string;
procedure EnsureDbDirectory(const DbPath: string);

implementation

uses
  SysUtils, lr_os;

function JoinPath(const A, B: string): string;
begin
  if A = '' then
    Exit(B);
  if B = '' then
    Exit(A);
  if A[Length(A)] = '/' then
    Result := A + B
  else
    Result := A + '/' + B;
end;

function ResolveDataDir: string;
var
  XdgData: string;
begin
  XdgData := GetEnvironmentVariable('XDG_DATA_HOME');
  if XdgData <> '' then
    Result := JoinPath(XdgData, 'listremo')
  else
    Result := JoinPath(ExpandHomePath('~/.local/share'), 'listremo');
end;

function ResolveDataFilePath(
  const CliPath, EnvVar, FileName: string
): string;
var
  EnvPath: string;
begin
  if CliPath <> '' then
    Exit(CliPath);
  EnvPath := GetEnvironmentVariable(EnvVar);
  if EnvPath <> '' then
    Exit(EnvPath);
  Result := JoinPath(ResolveDataDir, FileName);
end;

function ResolveDbPath(const CliDb: string = ''): string;
begin
  Result := ResolveDataFilePath(CliDb, 'LISTREMO_DB', 'listremo.db');
end;

function ResolveThumbsDbPath(const CliDb: string = ''): string;
begin
  Result := ResolveDataFilePath(CliDb, 'LISTREMO_THUMBS_DB', 'thumbs.db');
end;

function ResolveThumbsDataDir(
  const ThumbsDbPath: string;
  const CliDir: string = ''
): string;
var
  EnvDir, DbDir: string;
begin
  if CliDir <> '' then
    Exit(CliDir);
  EnvDir := GetEnvironmentVariable('LISTREMO_THUMBS_DIR');
  if EnvDir <> '' then
    Exit(EnvDir);
  if (ThumbsDbPath <> '') and (ThumbsDbPath <> ':memory:') then
  begin
    DbDir := ExtractFileDir(ThumbsDbPath);
    if (DbDir <> '') and (DbDir <> '.') then
      Exit(JoinPath(DbDir, 'thumbs_data'));
  end;
  Result := JoinPath(ResolveDataDir, 'thumbs_data');
end;

procedure EnsureDbDirectory(const DbPath: string);
var
  Dir: string;
begin
  if (DbPath = '') or (DbPath = ':memory:') then
    Exit;
  Dir := ExtractFileDir(DbPath);
  if (Dir <> '') and (not DirectoryExists(Dir)) then
    if not ForceDirectories(Dir) then
      raise Exception.CreateFmt(
        'Failed to create database directory: %s', [Dir]
      );
end;

end.
