unit lr_pattern;

{$mode objfpc}{$H+}
{$modeswitch advancedrecords}

interface

uses
  lr_model;

type
  TNamePattern = record
    Text: string;
    UseGlob: Boolean;
    function IsWildcard: Boolean;
    function ToSqlPattern: string;
  end;

function HasPatternWildcard(const S: string): Boolean;
function HasGlobWildcard(const S: string): Boolean;
function IsWildcardPattern(const S: string; UseGlob: Boolean): Boolean;
function UnescapePatternEscapes(const S: string): string;
function UserPatternToLike(const S: string): string;
function EscapeLikeLiteral(const S: string): string;
function GlobMatch(const Path, Pattern: string): Boolean;
function ParseIgnorePatterns(const Content: string): TStringArray;
function MatchesIgnoreList(
  const RelPath: string;
  IsDir: Boolean;
  const Patterns: TStringArray
): Boolean;

implementation

uses
  SysUtils, Classes;

function TNamePattern.IsWildcard: Boolean;
begin
  Result := IsWildcardPattern(Text, UseGlob);
end;

function TNamePattern.ToSqlPattern: string;
begin
  if UseGlob then
    Result := Text
  else
    Result := UserPatternToLike(Text);
end;

function HasPatternWildcard(const S: string): Boolean;
var
  I: SizeInt;
  Backslashes: SizeUInt;
begin
  Backslashes := 0;
  for I := 1 to Length(S) do
  begin
    if S[I] = '\' then
      Inc(Backslashes)
    else
    begin
      if (S[I] = '%') and ((Backslashes mod 2) = 0) then
        Exit(True);
      Backslashes := 0;
    end;
  end;
  Result := False;
end;

function HasGlobWildcard(const S: string): Boolean;
var
  I: SizeInt;
begin
  for I := 1 to Length(S) do
    if (S[I] = '*') or (S[I] = '?') or (S[I] = '[') then
      Exit(True);
  Result := False;
end;

function IsWildcardPattern(const S: string; UseGlob: Boolean): Boolean;
begin
  if UseGlob then
    Result := HasGlobWildcard(S)
  else
    Result := HasPatternWildcard(S);
end;

function UnescapePatternEscapes(const S: string): string;
var
  I, Len, OutLen: SizeInt;
  HasEsc: Boolean;
begin
  Len := Length(S);
  HasEsc := False;
  I := 1;
  while I < Len do
  begin
    if (S[I] = '\') and ((S[I + 1] = '%') or (S[I + 1] = '\')) then
    begin
      HasEsc := True;
      Break;
    end;
    Inc(I);
  end;
  if not HasEsc then
    Exit(S);

  SetLength(Result, Len);
  OutLen := 0;
  I := 1;
  while I <= Len do
  begin
    if (S[I] = '\') and (I < Len) and
       ((S[I + 1] = '%') or (S[I + 1] = '\')) then
    begin
      Inc(OutLen);
      Result[OutLen] := S[I + 1];
      Inc(I, 2);
    end
    else
    begin
      Inc(OutLen);
      Result[OutLen] := S[I];
      Inc(I);
    end;
  end;
  SetLength(Result, OutLen);
end;

function UserPatternToLike(const S: string): string;
var
  I, Len, OutLen: SizeInt;
  NeedsEsc: Boolean;
begin
  Len := Length(S);
  NeedsEsc := False;
  for I := 1 to Len do
    if (S[I] = '_') or (S[I] = '\') then
    begin
      NeedsEsc := True;
      Break;
    end;
  if not NeedsEsc then
    Exit(S);

  SetLength(Result, Len * 2);
  OutLen := 0;
  I := 1;
  while I <= Len do
  begin
    if S[I] = '\' then
    begin
      if (I < Len) and ((S[I + 1] = '%') or (S[I + 1] = '\')) then
      begin
        Inc(OutLen); Result[OutLen] := '\';
        Inc(OutLen); Result[OutLen] := S[I + 1];
        Inc(I, 2);
      end
      else
      begin
        Inc(OutLen); Result[OutLen] := '\';
        Inc(OutLen); Result[OutLen] := '\';
        Inc(I);
      end;
    end
    else if S[I] = '_' then
    begin
      Inc(OutLen); Result[OutLen] := '\';
      Inc(OutLen); Result[OutLen] := '_';
      Inc(I);
    end
    else
    begin
      Inc(OutLen); Result[OutLen] := S[I];
      Inc(I);
    end;
  end;
  SetLength(Result, OutLen);
end;

function EscapeLikeLiteral(const S: string): string;
var
  I, Len, OutLen: SizeInt;
  NeedsEsc: Boolean;
begin
  Len := Length(S);
  NeedsEsc := False;
  for I := 1 to Len do
    if (S[I] = '%') or (S[I] = '_') or (S[I] = '\') then
    begin
      NeedsEsc := True;
      Break;
    end;
  if not NeedsEsc then
    Exit(S);

  SetLength(Result, Len * 2);
  OutLen := 0;
  for I := 1 to Len do
  begin
    if (S[I] = '%') or (S[I] = '_') or (S[I] = '\') then
    begin
      Inc(OutLen);
      Result[OutLen] := '\';
    end;
    Inc(OutLen);
    Result[OutLen] := S[I];
  end;
  SetLength(Result, OutLen);
end;

function GlobMatchRec(
  const Path, Pattern: string;
  PI, PatI: SizeInt
): Boolean;
var
  PLen, PatLen, CloseIdx, J: SizeInt;
  Negated, Matched: Boolean;
  C, CStart, CEnd: Char;
begin
  PLen := Length(Path);
  PatLen := Length(Pattern);

  while PatI <= PatLen do
  begin
    case Pattern[PatI] of
      '*':
        begin
          while (PatI <= PatLen) and (Pattern[PatI] = '*') do
            Inc(PatI);
          if PatI > PatLen then
            Exit(True);
          for J := PI to PLen do
            if GlobMatchRec(Path, Pattern, J, PatI) then
              Exit(True);
          Exit(False);
        end;
      '?':
        begin
          if PI > PLen then
            Exit(False);
          Inc(PI);
          Inc(PatI);
        end;
      '[':
        begin
          if PI > PLen then
            Exit(False);
          C := Path[PI];
          Inc(PatI);
          Negated := False;
          if (PatI <= PatLen) and
             ((Pattern[PatI] = '!') or (Pattern[PatI] = '^')) then
          begin
            Negated := True;
            Inc(PatI);
          end;
          CloseIdx := PatI;
          if (CloseIdx <= PatLen) and (Pattern[CloseIdx] = ']') then
            Inc(CloseIdx);
          while (CloseIdx <= PatLen) and (Pattern[CloseIdx] <> ']') do
            Inc(CloseIdx);
          if CloseIdx > PatLen then
          begin
            if C <> '[' then
              Exit(False);
            Inc(PI);
            Continue;
          end;
          Matched := False;
          J := PatI;
          while J < CloseIdx do
          begin
            CStart := Pattern[J];
            if (J + 2 < CloseIdx) and (Pattern[J + 1] = '-') then
            begin
              CEnd := Pattern[J + 2];
              if (C >= CStart) and (C <= CEnd) then
                Matched := True;
              Inc(J, 3);
            end
            else
            begin
              if C = CStart then
                Matched := True;
              Inc(J);
            end;
          end;
          if Negated then
            Matched := not Matched;
          if not Matched then
            Exit(False);
          Inc(PI);
          PatI := CloseIdx + 1;
        end;
    else
      begin
        if (PI > PLen) or (Path[PI] <> Pattern[PatI]) then
          Exit(False);
        Inc(PI);
        Inc(PatI);
      end;
    end;
  end;
  Result := PI > PLen;
end;

function GlobMatch(const Path, Pattern: string): Boolean;
begin
  Result := GlobMatchRec(Path, Pattern, 1, 1);
end;

function ParseIgnorePatterns(const Content: string): TStringArray;
var
  Lines, Seen: TStringList;
  I, Count: SizeInt;
  Trimmed: string;
begin
  Result := nil;
  Lines := TStringList.Create;
  Seen := TStringList.Create;
  try
    Seen.Sorted := True;
    Seen.CaseSensitive := True;
    Seen.Duplicates := dupIgnore;
    Lines.Text := Content;
    Count := 0;
    SetLength(Result, Lines.Count);
    for I := 0 to Lines.Count - 1 do
    begin
      Trimmed := Trim(Lines[I]);
      if Trimmed = '' then
        Continue;
      if Seen.IndexOf(Trimmed) < 0 then
      begin
        Seen.Add(Trimmed);
        Result[Count] := Trimmed;
        Inc(Count);
      end;
    end;
    SetLength(Result, Count);
  finally
    Seen.Free;
    Lines.Free;
  end;
end;

function MatchesSingleIgnoreGlob(
  const RelPath: string;
  IsDir: Boolean;
  const RawPat: string
): Boolean;
var
  Pat: string;
  DirOnly: Boolean;
begin
  Pat := RawPat;
  while (Length(Pat) >= 2) and (Pat[1] = '.') and (Pat[2] = '/') do
    Delete(Pat, 1, 2);
  while (Length(Pat) > 0) and (Pat[1] = '/') do
    Delete(Pat, 1, 1);

  DirOnly := False;
  while (Length(Pat) > 0) and (Pat[Length(Pat)] = '/') do
  begin
    DirOnly := True;
    Delete(Pat, Length(Pat), 1);
  end;

  if Pat = '' then
    Exit(False);
  if DirOnly and (not IsDir) then
    Exit(False);
  Result := GlobMatch(RelPath, Pat);
end;

function MatchesIgnoreList(
  const RelPath: string;
  IsDir: Boolean;
  const Patterns: TStringArray
): Boolean;
var
  I: SizeInt;
begin
  if (RelPath = '') or (RelPath = '.') or (Length(Patterns) = 0) then
    Exit(False);
  for I := 0 to High(Patterns) do
    if MatchesSingleIgnoreGlob(RelPath, IsDir, Patterns[I]) then
      Exit(True);
  Result := False;
end;

end.
