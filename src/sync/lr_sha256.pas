unit lr_sha256;

{$mode objfpc}{$H+}
{$modeswitch advancedrecords}

interface

uses
  SysUtils;

type
  TSha256Digest = array[0..31] of Byte;

  TSha256PureState = record
    H: array[0..7] of LongWord;
    Buf: array[0..63] of Byte;
    BufLen: SizeUInt;
    TotalBytes: QWord;
  end;

  TSha256Context = record
  private
    FUseOpenSsl: Boolean;
    FCtx: Pointer;
    FPure: TSha256PureState;
  public
    procedure Init(ForcePurePascal: Boolean = False);
    procedure Update(const Data; Len: SizeUInt);
    procedure UpdateString(const S: string);
    function FinalDigest: TSha256Digest;
    function FinalHexLower: string;
    procedure Abort;
  end;

function Sha256DigestToHexLower(const Digest: TSha256Digest): string;
function Sha256String(const S: string): string;
function Sha256StringPurePascal(const S: string): string;
function IsOpenSslSha256Available: Boolean;

implementation

uses
  dynlibs, ctypes;

const
  K256: array[0..63] of LongWord = (
    $428a2f98, $71374491, $b5c0fbcf, $e9b5dba5,
    $3956c25b, $59f111f1, $923f82a4, $ab1c5ed5,
    $d807aa98, $12835b01, $243185be, $550c7dc3,
    $72be5d74, $80deb1fe, $9bdc06a7, $c19bf174,
    $e49b69c1, $efbe4786, $0fc19dc6, $240ca1cc,
    $2de92c6f, $4a7484aa, $5cb0a9dc, $76f988da,
    $983e5152, $a831c66d, $b00327c8, $bf597fc7,
    $c6e00bf3, $d5a79147, $06ca6351, $14292967,
    $27b70a85, $2e1b2138, $4d2c6dfc, $53380d13,
    $650a7354, $766a0abb, $81c2c92e, $92722c85,
    $a2bfe8a1, $a81a664b, $c24b8b70, $c76c51a3,
    $d192e819, $d6990624, $f40e3585, $106aa070,
    $19a4c116, $1e376c08, $2748774c, $34b0bcb5,
    $391c0cb3, $4ed8aa4a, $5b9cca4f, $682e6ff3,
    $748f82ee, $78a5636f, $84c87814, $8cc70208,
    $90befffa, $a4506ceb, $bef9a3f7, $c67178f2
  );

type
  TEvpMdCtxNew = function: Pointer; cdecl;
  TEvpMdCtxFree = procedure(Ctx: Pointer); cdecl;
  TEvpSha256 = function: Pointer; cdecl;
  TEvpDigestInitEx = function(
    Ctx: Pointer;
    MdType: Pointer;
    Engine: Pointer
  ): cint; cdecl;
  TEvpDigestUpdate = function(
    Ctx: Pointer;
    Data: Pointer;
    Cnt: csize_t
  ): cint; cdecl;
  TEvpDigestFinalEx = function(
    Ctx: Pointer;
    Md: PByte;
    SizeOut: pcuint
  ): cint; cdecl;

var
  CryptoLock: TRTLCriticalSection;
  CryptoChecked: Boolean = False;
  CryptoAvailable: Boolean = False;
  CryptoLib: TLibHandle = NilHandle;
  EvpMdCtxNew: TEvpMdCtxNew = nil;
  EvpMdCtxFree: TEvpMdCtxFree = nil;
  EvpSha256: TEvpSha256 = nil;
  EvpDigestInitEx: TEvpDigestInitEx = nil;
  EvpDigestUpdate: TEvpDigestUpdate = nil;
  EvpDigestFinalEx: TEvpDigestFinalEx = nil;

procedure EnsureOpenSslLoaded;
const
  LibNames: array[0..2] of string = (
    'libcrypto.so.3', 'libcrypto.so.1.1', 'libcrypto.so'
  );
var
  I: Integer;
  H: TLibHandle;
begin
  if CryptoChecked then
    Exit;
  EnterCriticalSection(CryptoLock);
  try
    if CryptoChecked then
      Exit;
    CryptoChecked := True;
    for I := Low(LibNames) to High(LibNames) do
    begin
      H := LoadLibrary(LibNames[I]);
      if H = NilHandle then
        Continue;
      Pointer(EvpMdCtxNew) := GetProcedureAddress(H, 'EVP_MD_CTX_new');
      Pointer(EvpMdCtxFree) := GetProcedureAddress(H, 'EVP_MD_CTX_free');
      Pointer(EvpSha256) := GetProcedureAddress(H, 'EVP_sha256');
      Pointer(EvpDigestInitEx) := GetProcedureAddress(H, 'EVP_DigestInit_ex');
      Pointer(EvpDigestUpdate) := GetProcedureAddress(H, 'EVP_DigestUpdate');
      Pointer(EvpDigestFinalEx) := GetProcedureAddress(H, 'EVP_DigestFinal_ex');
      if Assigned(EvpMdCtxNew) and Assigned(EvpMdCtxFree) and
         Assigned(EvpSha256) and Assigned(EvpDigestInitEx) and
         Assigned(EvpDigestUpdate) and Assigned(EvpDigestFinalEx) then
      begin
        CryptoLib := H;
        CryptoAvailable := True;
        Exit;
      end;
      UnloadLibrary(H);
    end;
  finally
    LeaveCriticalSection(CryptoLock);
  end;
end;

function IsOpenSslSha256Available: Boolean;
begin
  EnsureOpenSslLoaded;
  Result := CryptoAvailable;
end;

{ Pure Pascal FIPS 180-4 SHA-256 }

function Ror32(X: LongWord; N: Byte): LongWord; inline;
begin
  Result := (X shr N) or (X shl (32 - N));
end;

procedure PureTransform(var S: TSha256PureState; Block: PByte);
var
  W: array[0..63] of LongWord;
  A, B, C, D, E, F, G, H, S0, S1, Ch, Maj, T1, T2: LongWord;
  I: Integer;
begin
  for I := 0 to 15 do
    W[I] := (LongWord(Block[I * 4]) shl 24) or
            (LongWord(Block[I * 4 + 1]) shl 16) or
            (LongWord(Block[I * 4 + 2]) shl 8) or
            LongWord(Block[I * 4 + 3]);

  for I := 16 to 63 do
  begin
    S0 := Ror32(W[I - 15], 7) xor Ror32(W[I - 15], 18) xor (W[I - 15] shr 3);
    S1 := Ror32(W[I - 2], 17) xor Ror32(W[I - 2], 19) xor (W[I - 2] shr 10);
    {$PUSH}{$R-}{$Q-}
    W[I] := W[I - 16] + S0 + W[I - 7] + S1;
    {$POP}
  end;

  A := S.H[0]; B := S.H[1]; C := S.H[2]; D := S.H[3];
  E := S.H[4]; F := S.H[5]; G := S.H[6]; H := S.H[7];

  {$PUSH}{$R-}{$Q-}
  for I := 0 to 63 do
  begin
    S1 := Ror32(E, 6) xor Ror32(E, 11) xor Ror32(E, 25);
    Ch := (E and F) xor ((not E) and G);
    T1 := H + S1 + Ch + K256[I] + W[I];
    S0 := Ror32(A, 2) xor Ror32(A, 13) xor Ror32(A, 22);
    Maj := (A and B) xor (A and C) xor (B and C);
    T2 := S0 + Maj;

    H := G;
    G := F;
    F := E;
    E := D + T1;
    D := C;
    C := B;
    B := A;
    A := T1 + T2;
  end;

  Inc(S.H[0], A); Inc(S.H[1], B); Inc(S.H[2], C); Inc(S.H[3], D);
  Inc(S.H[4], E); Inc(S.H[5], F); Inc(S.H[6], G); Inc(S.H[7], H);
  {$POP}
end;

procedure PureInit(var S: TSha256PureState);
begin
  S.H[0] := $6a09e667;
  S.H[1] := $bb67ae85;
  S.H[2] := $3c6ef372;
  S.H[3] := $a54ff53a;
  S.H[4] := $510e527f;
  S.H[5] := $9b05688c;
  S.H[6] := $1f83d9ab;
  S.H[7] := $5be0cd19;
  S.BufLen := 0;
  S.TotalBytes := 0;
end;

procedure PureUpdate(var S: TSha256PureState; Data: PByte; Len: SizeUInt);
var
  Space: SizeUInt;
begin
  if Len = 0 then
    Exit;
  Inc(S.TotalBytes, Len);

  if S.BufLen > 0 then
  begin
    Space := 64 - S.BufLen;
    if Len < Space then
    begin
      Move(Data^, S.Buf[S.BufLen], Len);
      Inc(S.BufLen, Len);
      Exit;
    end;
    Move(Data^, S.Buf[S.BufLen], Space);
    PureTransform(S, @S.Buf[0]);
    Inc(Data, Space);
    Dec(Len, Space);
    S.BufLen := 0;
  end;

  while Len >= 64 do
  begin
    PureTransform(S, Data);
    Inc(Data, 64);
    Dec(Len, 64);
  end;

  if Len > 0 then
  begin
    Move(Data^, S.Buf[0], Len);
    S.BufLen := Len;
  end;
end;

function PureFinal(var S: TSha256PureState): TSha256Digest;
var
  BitLen: QWord;
  I: Integer;
begin
  BitLen := S.TotalBytes * 8;
  S.Buf[S.BufLen] := $80;
  Inc(S.BufLen);

  if S.BufLen > 56 then
  begin
    if S.BufLen < 64 then
      FillChar(S.Buf[S.BufLen], 64 - S.BufLen, 0);
    PureTransform(S, @S.Buf[0]);
    S.BufLen := 0;
  end;

  if S.BufLen < 56 then
    FillChar(S.Buf[S.BufLen], 56 - S.BufLen, 0);

  for I := 0 to 7 do
    S.Buf[56 + I] := Byte((BitLen shr (56 - I * 8)) and $FF);

  PureTransform(S, @S.Buf[0]);

  for I := 0 to 7 do
  begin
    Result[I * 4]     := Byte((S.H[I] shr 24) and $FF);
    Result[I * 4 + 1] := Byte((S.H[I] shr 16) and $FF);
    Result[I * 4 + 2] := Byte((S.H[I] shr 8) and $FF);
    Result[I * 4 + 3] := Byte(S.H[I] and $FF);
  end;
end;

{ TSha256Context }

procedure TSha256Context.Init(ForcePurePascal: Boolean);
begin
  FCtx := nil;
  FUseOpenSsl := False;
  if (not ForcePurePascal) and IsOpenSslSha256Available then
  begin
    FCtx := EvpMdCtxNew();
    if FCtx <> nil then
    begin
      if EvpDigestInitEx(FCtx, EvpSha256(), nil) = 1 then
      begin
        FUseOpenSsl := True;
        Exit;
      end;
      EvpMdCtxFree(FCtx);
      FCtx := nil;
    end;
  end;
  PureInit(FPure);
end;

procedure TSha256Context.Update(const Data; Len: SizeUInt);
begin
  if Len = 0 then
    Exit;
  if FUseOpenSsl then
  begin
    if EvpDigestUpdate(FCtx, @Data, csize_t(Len)) <> 1 then
      raise Exception.Create('OpenSSL EVP_DigestUpdate failed.');
  end
  else
    PureUpdate(FPure, PByte(@Data), Len);
end;

procedure TSha256Context.UpdateString(const S: string);
begin
  if Length(S) > 0 then
    Update(S[1], Length(S));
end;

function TSha256Context.FinalDigest: TSha256Digest;
var
  OutLen: cuint;
begin
  FillChar(Result, SizeOf(Result), 0);
  if FUseOpenSsl then
  begin
    OutLen := 32;
    try
      if EvpDigestFinalEx(FCtx, @Result[0], @OutLen) <> 1 then
        raise Exception.Create('OpenSSL EVP_DigestFinal_ex failed.');
    finally
      EvpMdCtxFree(FCtx);
      FCtx := nil;
      FUseOpenSsl := False;
    end;
  end
  else
    Result := PureFinal(FPure);
end;

function TSha256Context.FinalHexLower: string;
begin
  Result := Sha256DigestToHexLower(FinalDigest);
end;

procedure TSha256Context.Abort;
begin
  if FUseOpenSsl and (FCtx <> nil) then
  begin
    EvpMdCtxFree(FCtx);
    FCtx := nil;
    FUseOpenSsl := False;
  end;
end;

function Sha256DigestToHexLower(const Digest: TSha256Digest): string;
const
  HexChars: array[0..15] of Char = '0123456789abcdef';
var
  I: Integer;
begin
  SetLength(Result, 64);
  for I := 0 to 31 do
  begin
    Result[I * 2 + 1] := HexChars[Digest[I] shr 4];
    Result[I * 2 + 2] := HexChars[Digest[I] and $0F];
  end;
end;

function Sha256String(const S: string): string;
var
  Ctx: TSha256Context;
begin
  Ctx.Init(False);
  try
    Ctx.UpdateString(S);
    Result := Ctx.FinalHexLower;
  except
    Ctx.Abort;
    raise;
  end;
end;

function Sha256StringPurePascal(const S: string): string;
var
  Ctx: TSha256Context;
begin
  Ctx.Init(True);
  Ctx.UpdateString(S);
  Result := Ctx.FinalHexLower;
end;

initialization
  InitCriticalSection(CryptoLock);

finalization
  if CryptoLib <> NilHandle then
  begin
    UnloadLibrary(CryptoLib);
    CryptoLib := NilHandle;
  end;
  DoneCriticalSection(CryptoLock);

end.
