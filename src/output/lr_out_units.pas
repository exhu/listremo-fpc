unit lr_out_units;

{$mode objfpc}{$H+}

interface

function FormatHash(const H: string; FullHash: Boolean): string;
function FormatEntryType(IsDir: Boolean; ShortForm: Boolean = False): string;
function FormatFreeSpace(Bytes: QWord; HasFreeSpace: Boolean): string;
function FormatSizeHuman(Bytes: QWord): string;
function FormatUnixTime(Ts: Int64): string;
function FormatLastSync(Ts: Int64; HasLastSync: Boolean): string;
function FormatIso8601(UnixTs: Int64): string;
function FormatDurationMs(TotalMsecs: Int64): string;

implementation

uses
  SysUtils, DateUtils, lr_model;

var
  InvariantFmt: TFormatSettings;

function FormatHash(const H: string; FullHash: Boolean): string;
begin
  if FullHash or (H = EmptyHash) or (Length(H) <= 12) then
    Result := H
  else
    Result := Copy(H, 1, 12);
end;

function FormatEntryType(IsDir: Boolean; ShortForm: Boolean): string;
begin
  if ShortForm then
  begin
    if IsDir then
      Result := 'D'
    else
      Result := 'F';
  end
  else
  begin
    if IsDir then
      Result := 'DIR'
    else
      Result := 'FILE';
  end;
end;

function FormatSizeHuman(Bytes: QWord): string;
const
  Units: array[0..4] of string = ('KiB', 'MiB', 'GiB', 'TiB', 'PiB');
var
  D: Double;
  U: Integer;
begin
  if Bytes < 1024 then
    Exit(Format('%d B', [Bytes]));
  D := Double(Bytes) / 1024.0;
  U := 0;
  while (D >= 1024.0) and (U < High(Units)) do
  begin
    D := D / 1024.0;
    Inc(U);
  end;
  Result := Format('%.2f %s', [D, Units[U]], InvariantFmt);
end;

function FormatFreeSpace(Bytes: QWord; HasFreeSpace: Boolean): string;
begin
  if HasFreeSpace then
    Result := FormatSizeHuman(Bytes)
  else
    Result := '-';
end;

function FormatTimestamp(Ts: Int64; Sep: Char): string;
var
  Dt: TDateTime;
  Y, M, D, H, Min, S, Ms: Word;
begin
  Dt := UnixToDateTime(Ts, False);
  DecodeDateTime(Dt, Y, M, D, H, Min, S, Ms);
  Result := Format(
    '%.4d-%.2d-%.2d%s%.2d:%.2d:%.2d',
    [Y, M, D, Sep, H, Min, S]
  );
end;

function FormatUnixTime(Ts: Int64): string;
begin
  Result := FormatTimestamp(Ts, ' ');
end;

function FormatLastSync(Ts: Int64; HasLastSync: Boolean): string;
begin
  if not HasLastSync then
    Result := 'never'
  else
    Result := FormatUnixTime(Ts);
end;

function FormatIso8601(UnixTs: Int64): string;
begin
  if UnixTs <= 0 then
    Result := ''
  else
    Result := FormatTimestamp(UnixTs, 'T');
end;

function FormatDurationMs(TotalMsecs: Int64): string;
var
  TotalSeconds, Minutes, Secs, Hours, RemMinutes: Int64;
begin
  if TotalMsecs < 0 then
    TotalMsecs := 0;
  if TotalMsecs < 1000 then
    Exit(Format('%d ms', [TotalMsecs]));
  TotalSeconds := TotalMsecs div 1000;
  if TotalSeconds < 60 then
    Exit(Format('%.2f s', [Double(TotalMsecs) / 1000.0], InvariantFmt));
  Minutes := TotalSeconds div 60;
  Secs := TotalSeconds mod 60;
  if Minutes < 60 then
    Exit(Format('%dm %.2ds', [Minutes, Secs]));
  Hours := Minutes div 60;
  RemMinutes := Minutes mod 60;
  Result := Format('%dh %.2dm %.2ds', [Hours, RemMinutes, Secs]);
end;

initialization
  InvariantFmt := DefaultFormatSettings;
  InvariantFmt.DecimalSeparator := '.';

end.
