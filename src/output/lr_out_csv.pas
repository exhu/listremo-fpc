unit lr_out_csv;

{$mode objfpc}{$H+}

interface

uses
  lr_model;

function EscapeCsvField(const Val: string): string;
procedure PrintCsvRoots(const Summaries: TRootSummaryArray; var OutF: TextFile);
procedure PrintCsvEntries(const Entries: TEntryArray; var OutF: TextFile);
procedure PrintCsvDuplicates(
  const Groups: TDuplicateGroupArray;
  var OutF: TextFile
);
procedure PrintCsvUnique(const Entries: TEntryArray; var OutF: TextFile);

implementation

uses
  SysUtils, lr_out_units;

function NeedsCsvQuoting(const Val: string): Boolean;
var
  I: SizeInt;
begin
  for I := 1 to Length(Val) do
    if (Val[I] = ',') or (Val[I] = '"') or
       (Val[I] = #10) or (Val[I] = #13) then
      Exit(True);
  Result := False;
end;

function EscapeCsvField(const Val: string): string;
var
  I, OutLen: SizeInt;
begin
  if not NeedsCsvQuoting(Val) then
    Exit(Val);
  SetLength(Result, Length(Val) * 2 + 2);
  OutLen := 1;
  Result[1] := '"';
  for I := 1 to Length(Val) do
  begin
    if Val[I] = '"' then
    begin
      Inc(OutLen); Result[OutLen] := '"';
      Inc(OutLen); Result[OutLen] := '"';
    end
    else
    begin
      Inc(OutLen); Result[OutLen] := Val[I];
    end;
  end;
  Inc(OutLen);
  Result[OutLen] := '"';
  SetLength(Result, OutLen);
end;

procedure PrintCsvRoots(const Summaries: TRootSummaryArray; var OutF: TextFile);
var
  I: SizeInt;
  SyncStr, FreeStr: string;
begin
  WriteLn(OutF, 'name,path,last_sync,file_count,dir_count,total_size,free_space');
  for I := 0 to High(Summaries) do
  begin
    if Summaries[I].Root.HasLastSync then
      SyncStr := FormatIso8601(Summaries[I].Root.LastSync)
    else
      SyncStr := '';
    if Summaries[I].Root.HasFreeSpace then
      FreeStr := IntToStr(Summaries[I].Root.FreeSpace)
    else
      FreeStr := '';
    WriteLn(OutF,
      EscapeCsvField(Summaries[I].Root.Name) + ',' +
      EscapeCsvField(Summaries[I].Root.Path) + ',' +
      SyncStr + ',' +
      IntToStr(Summaries[I].FileCount) + ',' +
      IntToStr(Summaries[I].DirCount) + ',' +
      IntToStr(Summaries[I].TotalSize) + ',' +
      FreeStr
    );
  end;
end;

procedure PrintCsvEntries(const Entries: TEntryArray; var OutF: TextFile);
var
  I: SizeInt;
begin
  WriteLn(OutF, 'root,full_path,rel_path,type,size,mtime,sha256');
  for I := 0 to High(Entries) do
  begin
    WriteLn(OutF,
      EscapeCsvField(Entries[I].RootName) + ',' +
      EscapeCsvField(Entries[I].FullPath) + ',' +
      EscapeCsvField(Entries[I].RelPath) + ',' +
      FormatEntryType(Entries[I].IsDir, True) + ',' +
      IntToStr(Entries[I].Size) + ',' +
      FormatIso8601(Entries[I].Mtime) + ',' +
      EscapeCsvField(Entries[I].Sha256)
    );
  end;
end;

procedure WriteHashQueryRow(const E: TEntry; var OutF: TextFile);
begin
  WriteLn(OutF,
    EscapeCsvField(E.Sha256) + ',' +
    IntToStr(E.Size) + ',' +
    FormatEntryType(E.IsDir, True) + ',' +
    EscapeCsvField(E.RootName) + ',' +
    EscapeCsvField(E.FullPath) + ',' +
    EscapeCsvField(E.RelPath) + ',' +
    FormatIso8601(E.Mtime)
  );
end;

procedure PrintCsvDuplicates(
  const Groups: TDuplicateGroupArray;
  var OutF: TextFile
);
var
  I, J: SizeInt;
begin
  WriteLn(OutF, 'sha256,size,type,root,full_path,rel_path,mtime');
  for I := 0 to High(Groups) do
    for J := 0 to High(Groups[I].Entries) do
      WriteHashQueryRow(Groups[I].Entries[J], OutF);
end;

procedure PrintCsvUnique(const Entries: TEntryArray; var OutF: TextFile);
var
  I: SizeInt;
begin
  WriteLn(OutF, 'sha256,size,type,root,full_path,rel_path,mtime');
  for I := 0 to High(Entries) do
    WriteHashQueryRow(Entries[I], OutF);
end;

end.
