unit lr_cmd_query;

{$mode objfpc}{$H+}

interface

uses
  lr_model, lr_cli_context;

function HandleListCommand(
  var Ctx: TAppContext;
  const Args: TStringArray
): Integer;
function HandleDuplicatesCommand(
  var Ctx: TAppContext;
  const Args: TStringArray
): Integer;
function HandleUniqueCommand(
  var Ctx: TAppContext;
  const Args: TStringArray
): Integer;

implementation

uses
  SysUtils, lr_args, lr_pattern, lr_db_repo, lr_out_formatter;

procedure AppendEntryArray(var Dest: TEntryArray; const Src: TEntryArray);
var
  OldLen, I: SizeInt;
begin
  if Length(Src) = 0 then
    Exit;
  OldLen := Length(Dest);
  SetLength(Dest, OldLen + Length(Src));
  for I := 0 to High(Src) do
    Dest[OldLen + I] := Src[I];
end;

function HandleListCommand(
  var Ctx: TAppContext;
  const Args: TStringArray
): Integer;
var
  Cur: TArgCursor;
  Val: string;
  Filter: TListEntriesFilter;
  Targets: TStringArray;
  TargetCnt, I: SizeInt;
  Spec: TTargetSpec;
  RootRepo: TRootRepository;
  EntryRepo: TEntryRepository;
  Root: TRoot;
  AllEntries, Batch: TEntryArray;
  HadError: Boolean;
begin
  Filter := Default(TListEntriesFilter);
  Filter.TypeFilter := etAll;
  Filter.SortField := sfPath;
  Targets := nil;
  TargetCnt := 0;

  Cur := TArgCursor.Create(Args);
  while not Cur.Empty do
  begin
    if Cur.MatchFlag('--glob') then
      Filter.UseGlob := True
    else if Cur.MatchFlag('--hash') then
    begin
      if not Cur.NextValue('--hash', Filter.HashPattern) then
        Exit(1);
    end
    else if Cur.MatchFlag('--type') then
    begin
      if not Cur.NextValue('--type', Val) then
        Exit(1);
      if not ParseEntryType(Val, Filter.TypeFilter) then
      begin
        WriteLn(StdErr, Format(
          'Invalid type ''%s''. Valid values: all, file, dir.', [Val]
        ));
        Exit(1);
      end;
    end
    else if Cur.MatchFlag('--sort') then
    begin
      if not Cur.NextValue('--sort', Val) then
        Exit(1);
      if not ParseSortField(Val, Filter.SortField) then
      begin
        WriteLn(StdErr, Format(
          'Invalid sort ''%s''. Valid values: path, size, mtime.', [Val]
        ));
        Exit(1);
      end;
    end
    else if Cur.IsOption then
    begin
      WriteLn(StdErr, Format('Error: Unknown option ''%s'' for list.', [Cur.Front]));
      Exit(1);
    end
    else
    begin
      SetLength(Targets, TargetCnt + 1);
      Targets[TargetCnt] := Cur.Take;
      Inc(TargetCnt);
    end;
  end;

  if (TargetCnt = 0) and (Filter.HashPattern = '') then
  begin
    WriteLn(StdErr, 'Usage: listremo list [<target>...] [--hash <pattern>] [--glob] [--type all|file|dir] [--sort path|size|mtime]');
    Exit(1);
  end;

  RootRepo := TRootRepository.Create(Ctx.DbCtx.Db);
  EntryRepo := TEntryRepository.Create(Ctx.DbCtx.Db);
  AllEntries := nil;
  HadError := False;

  if TargetCnt = 0 then
  begin
    if Filter.UseGlob then
      AllEntries := EntryRepo.ListEntriesByPattern('*', Filter)
    else
      AllEntries := EntryRepo.ListEntriesByPattern('%', Filter);
  end
  else
  begin
    for I := 0 to TargetCnt - 1 do
    begin
      Spec := TTargetSpec.Parse(Targets[I], Filter.UseGlob);
      Filter.Subpath := Spec.Subpath;
      if IsWildcardPattern(Spec.RootName, Filter.UseGlob) then
      begin
        Batch := EntryRepo.ListEntriesByPattern(Spec.RootName, Filter);
        AppendEntryArray(AllEntries, Batch);
      end
      else
      begin
        if not RootRepo.FindByName(
          UnescapePatternEscapes(Spec.RootName), Root
        ) then
        begin
          WriteLn(StdErr, Format('Error: Root ''%s'' not found.', [Spec.RootName]));
          HadError := True;
          Continue;
        end;
        Batch := EntryRepo.ListEntriesByRootId(Root.Id, Filter);
        AppendEntryArray(AllEntries, Batch);
      end;
    end;
  end;

  if HadError and (Length(AllEntries) = 0) then
    Exit(1);

  if not FormatEntries(AllEntries, Ctx.OutOpts) then
    Exit(1);

  if HadError then
    Result := 1
  else
    Result := 0;
end;

function ParseHashQueryArgs(
  const CmdName: string;
  const Args: TStringArray;
  out Filter: THashQueryFilter
): Boolean;
var
  Cur: TArgCursor;
  Val: string;
  RawTargets: TStringArray;
  Cnt, I: SizeInt;
begin
  Filter := Default(THashQueryFilter);
  Filter.TypeFilter := etFile;
  RawTargets := nil;
  Cnt := 0;

  Cur := TArgCursor.Create(Args);
  while not Cur.Empty do
  begin
    if Cur.MatchFlag('--glob') then
      Filter.UseGlob := True
    else if Cur.MatchFlag('--skip-empty') then
      Filter.SkipEmpty := True
    else if Cur.MatchFlag('--type') then
    begin
      if not Cur.NextValue('--type', Val) then
        Exit(False);
      if not ParseEntryType(Val, Filter.TypeFilter) then
      begin
        WriteLn(StdErr, Format(
          'Invalid type ''%s''. Valid values: all, file, dir.', [Val]
        ));
        Exit(False);
      end;
    end
    else if Cur.IsOption then
    begin
      WriteLn(StdErr, Format('Error: Unknown option ''%s'' for %s.', [
        Cur.Front, CmdName
      ]));
      Exit(False);
    end
    else
    begin
      SetLength(RawTargets, Cnt + 1);
      RawTargets[Cnt] := Cur.Take;
      Inc(Cnt);
    end;
  end;

  SetLength(Filter.Targets, Cnt);
  for I := 0 to Cnt - 1 do
    Filter.Targets[I] := TTargetSpec.Parse(RawTargets[I], Filter.UseGlob);
  Result := True;
end;

function HandleDuplicatesCommand(
  var Ctx: TAppContext;
  const Args: TStringArray
): Integer;
var
  Filter: THashQueryFilter;
  EntryRepo: TEntryRepository;
  Entries: TEntryArray;
  Groups: TDuplicateGroupArray;
begin
  if not ParseHashQueryArgs('duplicates', Args, Filter) then
    Exit(1);
  EntryRepo := TEntryRepository.Create(Ctx.DbCtx.Db);
  Entries := EntryRepo.ListDuplicates(Filter);
  Groups := GroupDuplicates(Entries);
  if not FormatDuplicates(Groups, Ctx.OutOpts) then
    Exit(1);
  Result := 0;
end;

function HandleUniqueCommand(
  var Ctx: TAppContext;
  const Args: TStringArray
): Integer;
var
  Filter: THashQueryFilter;
  EntryRepo: TEntryRepository;
  Entries: TEntryArray;
begin
  if not ParseHashQueryArgs('unique', Args, Filter) then
    Exit(1);
  EntryRepo := TEntryRepository.Create(Ctx.DbCtx.Db);
  Entries := EntryRepo.ListUnique(Filter);
  if not FormatUnique(Entries, Ctx.OutOpts) then
    Exit(1);
  Result := 0;
end;

end.
