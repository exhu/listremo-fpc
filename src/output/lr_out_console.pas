unit lr_out_console;

{$mode objfpc}{$H+}

interface

uses
  SysUtils, lr_model, lr_out_options, lr_progress;

type
  TConsoleProgressReporter = class
  private
    FStyler: TStyler;
    FIntervalMs: QWord;
    FIsTty: Boolean;
    FHasOutput: Boolean;
    FLastPhase: TSyncPhase;
    FLastUpdateMs: QWord;
    FLastVisibleLen: SizeUInt;
    function FormatProgressLine(
      const Progress: TSyncProgress;
      out VisibleLen: SizeUInt
    ): string;
    procedure RenderLine(const Line: string; VisibleLen: SizeUInt);
  public
    constructor Create(
      const Opts: TOutputOptions;
      IntervalMs: Cardinal = 1000
    );
    procedure Update(const Progress: TSyncProgress);
    procedure Clear;
  end;

function ResolveColorEnabled(Mode: TColorMode; OutIsTty: Boolean): Boolean;
procedure PrintRoots(
  const Summaries: TRootSummaryArray;
  const Opts: TOutputOptions;
  var OutF: TextFile
);
procedure PrintEntries(
  const Entries: TEntryArray;
  const Opts: TOutputOptions;
  var OutF: TextFile
);
procedure PrintDuplicates(
  const Groups: TDuplicateGroupArray;
  const Opts: TOutputOptions;
  var OutF: TextFile
);
procedure PrintUnique(
  const Entries: TEntryArray;
  const Opts: TOutputOptions;
  var OutF: TextFile
);

implementation

uses
  lr_os, lr_out_units;

function ResolveColorEnabled(Mode: TColorMode; OutIsTty: Boolean): Boolean;
begin
  case Mode of
    cmAlways: Result := True;
    cmNever:  Result := False;
  else
    Result := OutIsTty;
  end;
end;

function PadRight(const S: string; Width: SizeInt): string;
begin
  if Length(S) >= Width then
    Result := S
  else
    Result := S + StringOfChar(' ', Width - Length(S));
end;

function PadLeft(const S: string; Width: SizeInt): string;
begin
  if Length(S) >= Width then
    Result := S
  else
    Result := StringOfChar(' ', Width - Length(S)) + S;
end;

function TruncateMiddle(const S: string; MaxLen: SizeUInt): string;
var
  Half: SizeUInt;
begin
  if SizeUInt(Length(S)) <= MaxLen then
    Exit(S);
  if MaxLen <= 3 then
    Exit(Copy(S, 1, MaxLen));
  Half := (MaxLen - 3) div 2;
  Result := Copy(S, 1, Half) + '...' +
            Copy(S, Length(S) - SizeInt(MaxLen - 3 - Half) + 1, MaxInt);
end;

{ TConsoleProgressReporter }

constructor TConsoleProgressReporter.Create(
  const Opts: TOutputOptions;
  IntervalMs: Cardinal
);
begin
  inherited Create;
  FStyler := Opts.Styler;
  FIntervalMs := IntervalMs;
  FIsTty := (Opts.Format = ofConsole) and IsStdoutTty;
  FHasOutput := False;
  FLastUpdateMs := 0;
  FLastVisibleLen := 0;
end;

function TConsoleProgressReporter.FormatProgressLine(
  const Progress: TSyncProgress;
  out VisibleLen: SizeUInt
): string;
var
  IsHash: Boolean;
  Tag, StyledTag, SizeStr, PrefixTail, StyledPrefix, RawPath, DispPath: string;
  Pct: Integer;
  TermWidth, VisPrefixLen, Avail: SizeUInt;
begin
  if Progress.Phase = spSaving then
  begin
    RawPath := '  Saving database entries...';
    VisibleLen := Length(RawPath);
    if FStyler.Enabled then
      Result := FStyler.Header(RawPath)
    else
      Result := RawPath;
    Exit;
  end;

  IsHash := Progress.Phase = spHashing;
  if IsHash then
  begin
    Tag := '[hash]';
    StyledTag := FStyler.Size(Tag);
  end
  else
  begin
    Tag := '[scan]';
    StyledTag := FStyler.Header(Tag);
  end;

  SizeStr := FormatSizeHuman(Progress.TotalBytes);
  PrefixTail := Format(
    ' %d files, %d dirs (%s) | ',
    [Progress.FileCount, Progress.DirCount, SizeStr]
  );
  StyledPrefix := '  ' + StyledTag + PrefixTail;

  RawPath := Progress.CurrentPath;
  if IsHash and (Progress.FileBytesTotal > 0) then
  begin
    Pct := Integer((Progress.FileBytesHashed * 100) div Progress.FileBytesTotal);
    RawPath := Format('%s (%d%%)', [Progress.CurrentPath, Pct]);
  end;

  TermWidth := GetTerminalWidth(1);
  VisPrefixLen := 2 + SizeUInt(Length(Tag)) + SizeUInt(Length(PrefixTail));
  if TermWidth > VisPrefixLen + 1 then
    Avail := TermWidth - VisPrefixLen - 1
  else
    Avail := 10;

  DispPath := TruncateMiddle(RawPath, Avail);
  VisibleLen := VisPrefixLen + SizeUInt(Length(DispPath));
  Result := StyledPrefix + DispPath;
end;

procedure TConsoleProgressReporter.RenderLine(
  const Line: string;
  VisibleLen: SizeUInt
);
var
  Spaces: string;
begin
  if FStyler.Enabled then
    Write(StdOut, #13, Line, #27'[K')
  else
  begin
    if FLastVisibleLen > VisibleLen then
      Spaces := StringOfChar(' ', FLastVisibleLen - VisibleLen)
    else
      Spaces := '';
    Write(StdOut, #13, Line, Spaces);
  end;
  Flush(StdOut);
  FLastVisibleLen := VisibleLen;
end;

procedure TConsoleProgressReporter.Update(const Progress: TSyncProgress);
var
  NowMs: QWord;
  PhaseChanged: Boolean;
  Line: string;
  VisLen: SizeUInt;
begin
  if not FIsTty then
    Exit;
  NowMs := GetTickCount64;
  PhaseChanged := (not FHasOutput) or (Progress.Phase <> FLastPhase);
  if (not PhaseChanged) and ((NowMs - FLastUpdateMs) < FIntervalMs) then
    Exit;
  FLastUpdateMs := NowMs;
  FLastPhase := Progress.Phase;
  FHasOutput := True;
  Line := FormatProgressLine(Progress, VisLen);
  RenderLine(Line, VisLen);
end;

procedure TConsoleProgressReporter.Clear;
begin
  if (not FIsTty) or (FLastVisibleLen = 0) then
    Exit;
  if FStyler.Enabled then
    Write(StdOut, #13#27'[K')
  else
    Write(StdOut, #13, StringOfChar(' ', FLastVisibleLen), #13);
  Flush(StdOut);
  FLastVisibleLen := 0;
end;

{ Table printers }

procedure PrintRoots(
  const Summaries: TRootSummaryArray;
  const Opts: TOutputOptions;
  var OutF: TextFile
);
var
  I: SizeInt;
  NameW, PathW, SyncW, FilesW, DirsW, SizeW, FreeW: SizeInt;
  SyncStrs, FileStrs, DirStrs, SizeStrs, FreeStrs: TStringArray;
begin
  if Length(Summaries) = 0 then
  begin
    WriteLn(OutF, 'No storage roots registered.');
    Exit;
  end;

  NameW := 4; PathW := 4; SyncW := 9;
  FilesW := 5; DirsW := 4; SizeW := 4; FreeW := 4;

  SetLength(SyncStrs, Length(Summaries));
  SetLength(FileStrs, Length(Summaries));
  SetLength(DirStrs, Length(Summaries));
  SetLength(SizeStrs, Length(Summaries));
  SetLength(FreeStrs, Length(Summaries));

  for I := 0 to High(Summaries) do
  begin
    SyncStrs[I] := FormatLastSync(
      Summaries[I].Root.LastSync, Summaries[I].Root.HasLastSync
    );
    FileStrs[I] := IntToStr(Summaries[I].FileCount);
    DirStrs[I] := IntToStr(Summaries[I].DirCount);
    SizeStrs[I] := FormatSizeHuman(Summaries[I].TotalSize);
    FreeStrs[I] := FormatFreeSpace(
      Summaries[I].Root.FreeSpace, Summaries[I].Root.HasFreeSpace
    );

    if Length(Summaries[I].Root.Name) > NameW then
      NameW := Length(Summaries[I].Root.Name);
    if Length(Summaries[I].Root.Path) > PathW then
      PathW := Length(Summaries[I].Root.Path);
    if Length(SyncStrs[I]) > SyncW then
      SyncW := Length(SyncStrs[I]);
    if Length(FileStrs[I]) > FilesW then
      FilesW := Length(FileStrs[I]);
    if Length(DirStrs[I]) > DirsW then
      DirsW := Length(DirStrs[I]);
    if Length(SizeStrs[I]) > SizeW then
      SizeW := Length(SizeStrs[I]);
    if Length(FreeStrs[I]) > FreeW then
      FreeW := Length(FreeStrs[I]);
  end;

  WriteLn(OutF,
    Opts.Styler.Header(PadRight('NAME', NameW)) + '  ' +
    Opts.Styler.Header(PadRight('PATH', PathW)) + '  ' +
    Opts.Styler.Header(PadRight('LAST SYNC', SyncW)) + '  ' +
    Opts.Styler.Header(PadLeft('FILES', FilesW)) + '  ' +
    Opts.Styler.Header(PadLeft('DIRS', DirsW)) + '  ' +
    Opts.Styler.Header(PadLeft('SIZE', SizeW)) + '  ' +
    Opts.Styler.Header(PadLeft('FREE', FreeW))
  );

  for I := 0 to High(Summaries) do
  begin
    WriteLn(OutF,
      Opts.Styler.Root(PadRight(Summaries[I].Root.Name, NameW)) + '  ' +
      PadRight(Summaries[I].Root.Path, PathW) + '  ' +
      Opts.Styler.Date(PadRight(SyncStrs[I], SyncW)) + '  ' +
      PadLeft(FileStrs[I], FilesW) + '  ' +
      PadLeft(DirStrs[I], DirsW) + '  ' +
      Opts.Styler.Size(PadLeft(SizeStrs[I], SizeW)) + '  ' +
      Opts.Styler.Size(PadLeft(FreeStrs[I], FreeW))
    );
  end;
end;

procedure PrintEntries(
  const Entries: TEntryArray;
  const Opts: TOutputOptions;
  var OutF: TextFile
);
var
  I: SizeInt;
  SizeW, HashW: SizeInt;
  SizeStr, DateStr, HashStr, TypeStr, PathStr: string;
  Stats: TEntryStats;
begin
  if Length(Entries) = 0 then
  begin
    WriteLn(OutF, 'No entries found.');
    Exit;
  end;

  SizeW := 10;
  if Opts.FullHash then
    HashW := 64
  else
    HashW := 12;

  WriteLn(OutF,
    Opts.Styler.Header(PadRight('TYPE', 4)) + '  ' +
    Opts.Styler.Header(PadLeft('SIZE', SizeW)) + '  ' +
    Opts.Styler.Header(PadRight('MODIFIED', 19)) + '  ' +
    Opts.Styler.Header(PadRight('HASH', HashW)) + '  ' +
    Opts.Styler.Header('PATH')
  );

  for I := 0 to High(Entries) do
  begin
    TypeStr := PadRight(FormatEntryType(Entries[I].IsDir), 4);
    SizeStr := PadLeft(FormatSizeHuman(Entries[I].Size), SizeW);
    DateStr := FormatUnixTime(Entries[I].Mtime);
    HashStr := PadRight(FormatHash(Entries[I].Sha256, Opts.FullHash), HashW);
    PathStr := Entries[I].FullPath;
    if Entries[I].IsDir then
      PathStr := Opts.Styler.Dir(PathStr);

    WriteLn(OutF,
      TypeStr + '  ' +
      Opts.Styler.Size(SizeStr) + '  ' +
      Opts.Styler.Date(DateStr) + '  ' +
      Opts.Styler.Hash(HashStr) + '  ' +
      PathStr
    );
  end;

  Stats := CountEntries(Entries);
  WriteLn(OutF, Format(
    'Total: %d files, %d dirs (%s)',
    [Stats.FileCount, Stats.DirCount, FormatSizeHuman(Stats.TotalSize)]
  ));
end;

procedure PrintDuplicates(
  const Groups: TDuplicateGroupArray;
  const Opts: TOutputOptions;
  var OutF: TextFile
);
var
  I, J: SizeInt;
  Stats: TDuplicateStats;
  HashStr, SizeStr, TypeStr, PathStr: string;
begin
  if Length(Groups) = 0 then
  begin
    WriteLn(OutF, 'No duplicate entries found.');
    Exit;
  end;

  for I := 0 to High(Groups) do
  begin
    if I > 0 then
      WriteLn(OutF);
    HashStr := FormatHash(Groups[I].Sha256, Opts.FullHash);
    SizeStr := FormatSizeHuman(Groups[I].Size);
    TypeStr := FormatEntryType(Groups[I].IsDir);
    WriteLn(OutF, Format(
      'Group %d: [%s] %s (%d copies) hash=%s',
      [
        I + 1,
        TypeStr,
        Opts.Styler.Size(SizeStr),
        Length(Groups[I].Entries),
        Opts.Styler.Hash(HashStr)
      ]
    ));
    for J := 0 to High(Groups[I].Entries) do
    begin
      PathStr := Groups[I].Entries[J].FullPath;
      if Groups[I].Entries[J].IsDir then
        PathStr := Opts.Styler.Dir(PathStr);
      WriteLn(OutF,
        '  ' + Opts.Styler.Date(FormatUnixTime(Groups[I].Entries[J].Mtime)) +
        '  ' + PathStr
      );
    end;
  end;

  Stats := SummarizeDuplicates(Groups);
  WriteLn(OutF);
  WriteLn(OutF, Format(
    'Total: %d duplicate group(s), %d duplicate copies (%s)',
    [
      Stats.GroupCount,
      Stats.DuplicateCopies,
      FormatSizeHuman(Stats.DuplicateBytes)
    ]
  ));
end;

procedure PrintUnique(
  const Entries: TEntryArray;
  const Opts: TOutputOptions;
  var OutF: TextFile
);
var
  Stats: TEntryStats;
begin
  if Length(Entries) = 0 then
  begin
    WriteLn(OutF, 'No unique entries found.');
    Exit;
  end;
  PrintEntries(Entries, Opts, OutF);
  Stats := CountEntries(Entries);
  WriteLn(OutF, Format(
    'Unique: %d entries (%d files, %d dirs, %s)',
    [
      Length(Entries),
      Stats.FileCount,
      Stats.DirCount,
      FormatSizeHuman(Stats.TotalSize)
    ]
  ));
end;

end.
