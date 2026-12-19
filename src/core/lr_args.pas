unit lr_args;

{$mode objfpc}{$H+}
{$modeswitch advancedrecords}

interface

uses
  lr_model;

type
  TArgCursor = record
  private
    FArgs: TStringArray;
    FIdx: SizeInt;
  public
    class function Create(
      const Args: TStringArray;
      StartIdx: SizeInt = 0
    ): TArgCursor; static;
    function Empty: Boolean;
    function Front: string;
    procedure PopFront;
    function Take: string;
    function MatchFlag(const LongFlag: string): Boolean;
    function MatchFlag(const ShortFlag, LongFlag: string): Boolean;
    function NextValue(const OptionName: string; out Val: string): Boolean;
    function IsOption: Boolean;
  end;

function IsFlag(const S: string): Boolean;
function CollectCliArgs: TStringArray;

implementation

uses
  SysUtils;

function IsFlag(const S: string): Boolean;
begin
  Result := (Length(S) > 0) and (S[1] = '-');
end;

function CollectCliArgs: TStringArray;
var
  I, Cnt: SizeInt;
begin
  Cnt := ParamCount;
  SetLength(Result, Cnt);
  for I := 1 to Cnt do
    Result[I - 1] := ParamStr(I);
end;

class function TArgCursor.Create(
  const Args: TStringArray;
  StartIdx: SizeInt
): TArgCursor;
begin
  Result.FArgs := Args;
  Result.FIdx := StartIdx;
end;

function TArgCursor.Empty: Boolean;
begin
  Result := FIdx >= Length(FArgs);
end;

function TArgCursor.Front: string;
begin
  if Empty then
    Result := ''
  else
    Result := FArgs[FIdx];
end;

procedure TArgCursor.PopFront;
begin
  if not Empty then
    Inc(FIdx);
end;

function TArgCursor.Take: string;
begin
  Result := Front;
  PopFront;
end;

function TArgCursor.MatchFlag(const LongFlag: string): Boolean;
begin
  Result := MatchFlag('', LongFlag);
end;

function TArgCursor.MatchFlag(const ShortFlag, LongFlag: string): Boolean;
var
  S: string;
begin
  if Empty then
    Exit(False);
  S := FArgs[FIdx];
  if ((ShortFlag <> '') and (S = ShortFlag)) or
     ((LongFlag <> '') and (S = LongFlag)) then
  begin
    PopFront;
    Exit(True);
  end;
  Result := False;
end;

function TArgCursor.NextValue(
  const OptionName: string;
  out Val: string
): Boolean;
begin
  if Empty then
  begin
    WriteLn(StdErr, Format('Error: Missing value for %s option.', [OptionName]));
    Val := '';
    Exit(False);
  end;
  Val := Front;
  PopFront;
  Result := True;
end;

function TArgCursor.IsOption: Boolean;
begin
  Result := (not Empty) and IsFlag(FArgs[FIdx]);
end;

end.
