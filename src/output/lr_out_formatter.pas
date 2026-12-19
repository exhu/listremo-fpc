unit lr_out_formatter;

{$mode objfpc}{$H+}

interface

uses
  lr_model, lr_out_options;

function FormatRoots(
  const Summaries: TRootSummaryArray;
  const Opts: TOutputOptions
): Boolean;
function FormatEntries(
  const Entries: TEntryArray;
  const Opts: TOutputOptions
): Boolean;
function FormatDuplicates(
  const Groups: TDuplicateGroupArray;
  const Opts: TOutputOptions
): Boolean;
function FormatUnique(
  const Entries: TEntryArray;
  const Opts: TOutputOptions
): Boolean;

implementation

uses
  SysUtils, lr_out_console, lr_out_csv, lr_out_html, lr_out_thumbs;

function OpenOutputTarget(
  const Opts: TOutputOptions;
  out OutF: TextFile;
  out IsFile: Boolean
): Boolean;
var
  Dir: string;
begin
  IsFile := False;
  if Opts.OutputPath = '' then
  begin
    OutF := StdOut;
    Exit(True);
  end;
  Dir := ExtractFileDir(Opts.OutputPath);
  if (Dir <> '') and (not DirectoryExists(Dir)) then
    if not ForceDirectories(Dir) then
    begin
      WriteLn(StdErr, Format(
        'Error: Failed to create output directory: %s', [Dir]
      ));
      Exit(False);
    end;
  try
    AssignFile(OutF, Opts.OutputPath);
    Rewrite(OutF);
    IsFile := True;
    Result := True;
  except
    on E: Exception do
    begin
      WriteLn(StdErr, Format(
        'Error: Failed to open output file %s: %s',
        [Opts.OutputPath, E.Message]
      ));
      Result := False;
    end;
  end;
end;

function MaybeOpenThumbExporter(
  const Opts: TOutputOptions;
  out Exporter: THtmlThumbExporter
): Boolean;
var
  ErrMsg: string;
begin
  Exporter := nil;
  if (Opts.Format <> ofHtml) or (Opts.Thumbs.ThumbsDbPath = '') then
    Exit(True);
  if not THtmlThumbExporter.Open(
    Opts.Thumbs, Opts.OutputPath, Exporter, ErrMsg
  ) then
  begin
    WriteLn(StdErr, 'Error: ', ErrMsg);
    Exit(False);
  end;
  Result := True;
end;

function FormatRoots(
  const Summaries: TRootSummaryArray;
  const Opts: TOutputOptions
): Boolean;
var
  OutF: TextFile;
  IsFile: Boolean;
begin
  if not OpenOutputTarget(Opts, OutF, IsFile) then
    Exit(False);
  try
    case Opts.Format of
      ofConsole: PrintRoots(Summaries, Opts, OutF);
      ofCsv:     PrintCsvRoots(Summaries, OutF);
      ofHtml:    PrintHtmlRoots(Summaries, Opts, OutF);
    end;
    Result := True;
  finally
    if IsFile then
      CloseFile(OutF)
    else
      Flush(OutF);
  end;
end;

function FormatEntries(
  const Entries: TEntryArray;
  const Opts: TOutputOptions
): Boolean;
var
  OutF: TextFile;
  IsFile: Boolean;
  Exporter: THtmlThumbExporter;
begin
  if not MaybeOpenThumbExporter(Opts, Exporter) then
    Exit(False);
  try
    if not OpenOutputTarget(Opts, OutF, IsFile) then
      Exit(False);
    try
      case Opts.Format of
        ofConsole: PrintEntries(Entries, Opts, OutF);
        ofCsv:     PrintCsvEntries(Entries, OutF);
        ofHtml:    PrintHtmlEntries(Entries, Opts, OutF, Exporter);
      end;
      Result := True;
    finally
      if IsFile then
        CloseFile(OutF)
      else
        Flush(OutF);
    end;
  finally
    Exporter.Free;
  end;
end;

function FormatDuplicates(
  const Groups: TDuplicateGroupArray;
  const Opts: TOutputOptions
): Boolean;
var
  OutF: TextFile;
  IsFile: Boolean;
  Exporter: THtmlThumbExporter;
begin
  if not MaybeOpenThumbExporter(Opts, Exporter) then
    Exit(False);
  try
    if not OpenOutputTarget(Opts, OutF, IsFile) then
      Exit(False);
    try
      case Opts.Format of
        ofConsole: PrintDuplicates(Groups, Opts, OutF);
        ofCsv:     PrintCsvDuplicates(Groups, OutF);
        ofHtml:    PrintHtmlDuplicates(Groups, Opts, OutF, Exporter);
      end;
      Result := True;
    finally
      if IsFile then
        CloseFile(OutF)
      else
        Flush(OutF);
    end;
  finally
    Exporter.Free;
  end;
end;

function FormatUnique(
  const Entries: TEntryArray;
  const Opts: TOutputOptions
): Boolean;
var
  OutF: TextFile;
  IsFile: Boolean;
  Exporter: THtmlThumbExporter;
begin
  if not MaybeOpenThumbExporter(Opts, Exporter) then
    Exit(False);
  try
    if not OpenOutputTarget(Opts, OutF, IsFile) then
      Exit(False);
    try
      case Opts.Format of
        ofConsole: PrintUnique(Entries, Opts, OutF);
        ofCsv:     PrintCsvUnique(Entries, OutF);
        ofHtml:    PrintHtmlUnique(Entries, Opts, OutF, Exporter);
      end;
      Result := True;
    finally
      if IsFile then
        CloseFile(OutF)
      else
        Flush(OutF);
    end;
  finally
    Exporter.Free;
  end;
end;

end.
