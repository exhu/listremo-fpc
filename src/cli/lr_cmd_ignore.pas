unit lr_cmd_ignore;

{$mode objfpc}{$H+}

interface

uses
  lr_model, lr_cli_context;

function HandleIgnoreCommand(
  var Ctx: TAppContext;
  const Args: TStringArray
): Integer;
function HandleIgnoreDeleteCommand(
  var Ctx: TAppContext;
  const Args: TStringArray
): Integer;

implementation

uses
  SysUtils, Classes, lr_version, lr_pattern, lr_db_repo;

function ReadFileToString(const FilePath: string): string;
var
  SL: TStringList;
begin
  SL := TStringList.Create;
  try
    SL.LoadFromFile(FilePath);
    Result := SL.Text;
  finally
    SL.Free;
  end;
end;

function HandleIgnoreCommand(
  var Ctx: TAppContext;
  const Args: TStringArray
): Integer;
var
  Repo: TRootRepository;
  Pat: TNamePattern;
  Roots: TRootArray;
  Patterns, Added, Existing: TStringArray;
  I, J: SizeInt;
  Content: string;
begin
  if Length(Args) = 0 then
  begin
    WriteLn(StdErr, 'Usage: listremo ignore <root-name-pattern> [ignore-list-file]');
    Exit(1);
  end;

  Repo := TRootRepository.Create(Ctx.DbCtx.Db);
  Pat.Text := Args[0];
  Pat.UseGlob := False;
  Roots := Repo.FindByNamePattern(Pat);
  if Length(Roots) = 0 then
  begin
    WriteLn(StdErr, Format('Error: No roots match pattern ''%s''.', [Args[0]]));
    Exit(1);
  end;

  if Length(Args) = 1 then
  begin
    for I := 0 to High(Roots) do
    begin
      Existing := Repo.ListIgnorePatterns(Roots[I].Id);
      WriteLn(Format('Ignore patterns for ''%s'' (%d):', [
        Roots[I].Name, Length(Existing)
      ]));
      for J := 0 to High(Existing) do
        WriteLn('  ', Existing[J]);
    end;
    Exit(0);
  end;

  if not RequireWritable(Ctx.DbCtx, SchemaVersion) then
    Exit(1);
  if not FileExists(Args[1]) then
  begin
    WriteLn(StdErr, Format('Error: Ignore list file not found: %s', [Args[1]]));
    Exit(1);
  end;

  Content := ReadFileToString(Args[1]);
  Patterns := ParseIgnorePatterns(Content);
  for I := 0 to High(Roots) do
  begin
    Added := Repo.AddIgnorePatterns(Roots[I].Id, Patterns);
    WriteLn(Format('Added %d ignore pattern(s) to ''%s'':', [
      Length(Added), Roots[I].Name
    ]));
    for J := 0 to High(Added) do
      WriteLn('  ', Added[J]);
  end;
  Result := 0;
end;

function HandleIgnoreDeleteCommand(
  var Ctx: TAppContext;
  const Args: TStringArray
): Integer;
var
  Repo: TRootRepository;
  Pat: TNamePattern;
  Roots: TRootArray;
  Removed: TStringArray;
  I, J: SizeInt;
begin
  if Length(Args) = 0 then
  begin
    WriteLn(StdErr, 'Usage: listremo ignore-delete <root-name-pattern>');
    Exit(1);
  end;
  if not RequireWritable(Ctx.DbCtx, SchemaVersion) then
    Exit(1);

  Repo := TRootRepository.Create(Ctx.DbCtx.Db);
  Pat.Text := Args[0];
  Pat.UseGlob := False;
  Roots := Repo.FindByNamePattern(Pat);
  if Length(Roots) = 0 then
  begin
    WriteLn(StdErr, Format('Error: No roots match pattern ''%s''.', [Args[0]]));
    Exit(1);
  end;

  for I := 0 to High(Roots) do
  begin
    Removed := Repo.ClearIgnorePatterns(Roots[I].Id);
    WriteLn(Format('Removed %d ignore pattern(s) from ''%s'':', [
      Length(Removed), Roots[I].Name
    ]));
    for J := 0 to High(Removed) do
      WriteLn('  ', Removed[J]);
  end;
  Result := 0;
end;

end.
