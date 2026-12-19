unit lrt_dimensions;

{$mode objfpc}{$H+}

interface

uses
  SysUtils, lrt_model;

type
  TImageDimensions = record
    Width: Cardinal;
    Height: Cardinal;
  end;

function ParseImageDimensions(
  const Data: TBytes;
  Fmt: TThumbFormat
): TImageDimensions;

implementation

function ReadBE16(const Data: TBytes; Off: SizeInt): Cardinal; inline;
begin
  Result := (Cardinal(Data[Off]) shl 8) or Cardinal(Data[Off + 1]);
end;

function ReadBE32(const Data: TBytes; Off: SizeInt): Cardinal; inline;
begin
  Result := (Cardinal(Data[Off]) shl 24) or
            (Cardinal(Data[Off + 1]) shl 16) or
            (Cardinal(Data[Off + 2]) shl 8) or
            Cardinal(Data[Off + 3]);
end;

function ReadLE16(const Data: TBytes; Off: SizeInt): Cardinal; inline;
begin
  Result := Cardinal(Data[Off]) or (Cardinal(Data[Off + 1]) shl 8);
end;

function ReadLE24(const Data: TBytes; Off: SizeInt): Cardinal; inline;
begin
  Result := Cardinal(Data[Off]) or
            (Cardinal(Data[Off + 1]) shl 8) or
            (Cardinal(Data[Off + 2]) shl 16);
end;

function ParsePngDimensions(const Data: TBytes): TImageDimensions;
begin
  Result.Width := 0;
  Result.Height := 0;
  if Length(Data) < 24 then
    Exit;
  if (Data[0] <> $89) or (Data[1] <> Ord('P')) or
     (Data[2] <> Ord('N')) or (Data[3] <> Ord('G')) then
    Exit;
  if (Data[12] <> Ord('I')) or (Data[13] <> Ord('H')) or
     (Data[14] <> Ord('D')) or (Data[15] <> Ord('R')) then
    Exit;
  Result.Width := ReadBE32(Data, 16);
  Result.Height := ReadBE32(Data, 20);
end;

function IsJpegSofMarker(M: Byte): Boolean; inline;
begin
  Result := ((M >= $C0) and (M <= $C3)) or
            ((M >= $C5) and (M <= $C7)) or
            ((M >= $C9) and (M <= $CB)) or
            ((M >= $CD) and (M <= $CF));
end;

function ParseJpegDimensions(const Data: TBytes): TImageDimensions;
var
  I, Len: SizeInt;
  Marker: Byte;
  SegLen: Cardinal;
begin
  Result.Width := 0;
  Result.Height := 0;
  Len := Length(Data);
  if (Len < 4) or (Data[0] <> $FF) or (Data[1] <> $D8) then
    Exit;
  I := 2;
  while I + 3 < Len do
  begin
    if Data[I] <> $FF then
      Exit;
    while (I < Len) and (Data[I] = $FF) do
      Inc(I);
    if (I >= Len) or (Data[I] = $D9) or (Data[I] = $DA) then
      Break;
    Marker := Data[I];
    Inc(I);
    if (Marker = $01) or ((Marker >= $D0) and (Marker <= $D8)) then
      Continue;
    if I + 1 >= Len then
      Break;
    SegLen := ReadBE16(Data, I);
    if (SegLen < 2) or (I + SizeInt(SegLen) > Len) then
      Break;
    if IsJpegSofMarker(Marker) and (SegLen >= 7) then
    begin
      Result.Width := ReadBE16(Data, I + 5);
      Result.Height := ReadBE16(Data, I + 3);
      Exit;
    end;
    Inc(I, SizeInt(SegLen));
  end;
end;

function ParseWebpDimensions(const Data: TBytes): TImageDimensions;
var
  B0, B1, B2, B3: Cardinal;
begin
  Result.Width := 0;
  Result.Height := 0;
  if Length(Data) < 30 then
    Exit;
  if (Data[0] <> Ord('R')) or (Data[1] <> Ord('I')) or
     (Data[2] <> Ord('F')) or (Data[3] <> Ord('F')) then
    Exit;
  if (Data[8] <> Ord('W')) or (Data[9] <> Ord('E')) or
     (Data[10] <> Ord('B')) or (Data[11] <> Ord('P')) then
    Exit;

  if (Data[12] = Ord('V')) and (Data[13] = Ord('P')) and
     (Data[14] = Ord('8')) and (Data[15] = Ord(' ')) then
  begin
    Result.Width := ReadLE16(Data, 26) and $3FFF;
    Result.Height := ReadLE16(Data, 28) and $3FFF;
    Exit;
  end;
  if (Data[12] = Ord('V')) and (Data[13] = Ord('P')) and
     (Data[14] = Ord('8')) and (Data[15] = Ord('L')) and
     (Data[20] = $2F) then
  begin
    B0 := Data[21];
    B1 := Data[22];
    B2 := Data[23];
    B3 := Data[24];
    Result.Width := (B0 or ((B1 and $3F) shl 8)) + 1;
    Result.Height := ((B1 shr 6) or (B2 shl 2) or ((B3 and $0F) shl 10)) + 1;
    Exit;
  end;
  if (Data[12] = Ord('V')) and (Data[13] = Ord('P')) and
     (Data[14] = Ord('8')) and (Data[15] = Ord('X')) then
  begin
    Result.Width := ReadLE24(Data, 24) + 1;
    Result.Height := ReadLE24(Data, 27) + 1;
  end;
end;

function ParseImageDimensions(
  const Data: TBytes;
  Fmt: TThumbFormat
): TImageDimensions;
begin
  case Fmt of
    tfPng:  Result := ParsePngDimensions(Data);
    tfJpeg: Result := ParseJpegDimensions(Data);
    tfWebp: Result := ParseWebpDimensions(Data);
  else
    Result.Width := 0;
    Result.Height := 0;
  end;
end;

end.
