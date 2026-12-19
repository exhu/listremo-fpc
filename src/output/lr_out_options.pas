unit lr_out_options;

{$mode objfpc}{$H+}
{$modeswitch advancedrecords}

interface

uses
  lrt_model;

type
  TOutputFormat = (ofConsole, ofCsv, ofHtml);
  TColorMode = (cmAuto, cmAlways, cmNever);

  TStyler = record
    Enabled: Boolean;
    function Wrap(const Text, Code: string): string;
    function Bold(const S: string): string;
    function Header(const S: string): string;
    function Root(const S: string): string;
    function Dir(const S: string): string;
    function Size(const S: string): string;
    function Hash(const S: string): string;
    function Date(const S: string): string;
  end;

  TOutputThumbOptions = record
    ThumbsDbPath: string;
    DataDir: string;
    Size: Cardinal;
    HasSize: Boolean;
    Format: TThumbFormat;
    HasFormat: Boolean;
    BusyTimeoutMs: Cardinal;
  end;

  TOutputOptions = record
    Format: TOutputFormat;
    Styler: TStyler;
    FullHash: Boolean;
    OutputPath: string;
    Thumbs: TOutputThumbOptions;
  end;

function DefaultOutputOptions: TOutputOptions;
function ParseOutputFormat(const Raw: string; out Val: TOutputFormat): Boolean;
function ParseColorMode(const Raw: string; out Val: TColorMode): Boolean;
procedure PrintInfo(const Opts: TOutputOptions; const Msg: string);

implementation

const
  AnsiBold   = '1';
  AnsiHeader = '1;36';
  AnsiRoot   = '1;35';
  AnsiDir    = '1;34';
  AnsiSize   = '33';
  AnsiHash   = '2;37';
  AnsiDate   = '32';

function TStyler.Wrap(const Text, Code: string): string;
begin
  if Enabled then
    Result := #27'[' + Code + 'm' + Text + #27'[0m'
  else
    Result := Text;
end;

function TStyler.Bold(const S: string): string;
begin
  Result := Wrap(S, AnsiBold);
end;

function TStyler.Header(const S: string): string;
begin
  Result := Wrap(S, AnsiHeader);
end;

function TStyler.Root(const S: string): string;
begin
  Result := Wrap(S, AnsiRoot);
end;

function TStyler.Dir(const S: string): string;
begin
  Result := Wrap(S, AnsiDir);
end;

function TStyler.Size(const S: string): string;
begin
  Result := Wrap(S, AnsiSize);
end;

function TStyler.Hash(const S: string): string;
begin
  Result := Wrap(S, AnsiHash);
end;

function TStyler.Date(const S: string): string;
begin
  Result := Wrap(S, AnsiDate);
end;

function DefaultOutputOptions: TOutputOptions;
begin
  Result := Default(TOutputOptions);
  Result.Format := ofConsole;
  Result.Thumbs.Size := DefaultThumbSize;
  Result.Thumbs.Format := tfWebp;
  Result.Thumbs.BusyTimeoutMs := 60000;
end;

function ParseOutputFormat(const Raw: string; out Val: TOutputFormat): Boolean;
begin
  if Raw = 'console' then
  begin
    Val := ofConsole;
    Exit(True);
  end;
  if Raw = 'csv' then
  begin
    Val := ofCsv;
    Exit(True);
  end;
  if Raw = 'html' then
  begin
    Val := ofHtml;
    Exit(True);
  end;
  Val := ofConsole;
  Result := False;
end;

function ParseColorMode(const Raw: string; out Val: TColorMode): Boolean;
begin
  if Raw = 'auto' then
  begin
    Val := cmAuto;
    Exit(True);
  end;
  if Raw = 'always' then
  begin
    Val := cmAlways;
    Exit(True);
  end;
  if Raw = 'never' then
  begin
    Val := cmNever;
    Exit(True);
  end;
  Val := cmAuto;
  Result := False;
end;

procedure PrintInfo(const Opts: TOutputOptions; const Msg: string);
begin
  if Opts.Format = ofConsole then
    WriteLn(Msg);
end;

end.
