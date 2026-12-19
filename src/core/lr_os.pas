unit lr_os;

{$mode objfpc}{$H+}

interface

uses
  SysUtils, BaseUnix, Unix, TermIO;

function UtcUnixNow: Int64;
function IsPidAlive(Pid: cint): Boolean;
function GetDeviceFreeSpace(const Path: string; out FreeBytes: QWord): Boolean;
function IsTty(Fd: cint): Boolean;
function IsStdoutTty: Boolean;
function GetTerminalWidth(Fd: cint = 1): Cardinal;
function GetLocalHostName: string;
function GetCpuCount: Cardinal;
function ExpandHomePath(const Path: string): string;
function CurrentProcessId: cint;

implementation

uses
  Classes;

function UtcUnixNow: Int64;
begin
  Result := fpTime;
end;

function IsPidAlive(Pid: cint): Boolean;
var
  Res: cint;
begin
  if Pid <= 0 then
    Exit(False);
  Res := fpKill(Pid, 0);
  if Res = 0 then
    Exit(True);
  Result := fpgeterrno <> ESysESRCH;
end;

function GetDeviceFreeSpace(const Path: string; out FreeBytes: QWord): Boolean;
var
  St: TStatFS;
begin
  FreeBytes := 0;
  if Path = '' then
    Exit(False);
  FillChar(St, SizeOf(St), 0);
  if fpStatFS(PAnsiChar(Path), @St) <> 0 then
    Exit(False);
  if St.bsize <= 0 then
    Exit(False);
  FreeBytes := QWord(St.bavail) * QWord(St.bsize);
  Result := True;
end;

function IsTty(Fd: cint): Boolean;
begin
  if Fd < 0 then
    Exit(False);
  Result := IsATTY(Fd) <> 0;
end;

function IsStdoutTty: Boolean;
begin
  Result := IsTty(StdOutputHandle);
end;

function GetTerminalWidth(Fd: cint = 1): Cardinal;
var
  Ws: TWinSize;
begin
  if Fd < 0 then
    Exit(80);
  FillChar(Ws, SizeOf(Ws), 0);
  if (fpIOCtl(Fd, TIOCGWINSZ, @Ws) = 0) and (Ws.ws_col > 0) then
    Result := Cardinal(Ws.ws_col)
  else
    Result := 80;
end;

function GetLocalHostName: string;
begin
  Result := GetHostName;
  if Result <> '' then
    Exit;
  Result := GetEnvironmentVariable('HOSTNAME');
  if Result <> '' then
    Exit;
  Result := GetEnvironmentVariable('HOST');
  if Result <> '' then
    Exit;
  Result := 'localhost';
end;

function GetCpuCount: Cardinal;
var
  N: Integer;
begin
  N := TThread.ProcessorCount;
  if N > 0 then
    Result := Cardinal(N)
  else
    Result := 1;
end;

function ExpandHomePath(const Path: string): string;
var
  Home: string;
begin
  if (Length(Path) > 0) and (Path[1] = '~') and
     ((Length(Path) = 1) or (Path[2] = '/')) then
  begin
    Home := GetEnvironmentVariable('HOME');
    if Home <> '' then
    begin
      while (Length(Home) > 1) and (Home[Length(Home)] = '/') do
        Delete(Home, Length(Home), 1);
      Exit(Home + Copy(Path, 2, MaxInt));
    end;
  end;
  Result := Path;
end;

function CurrentProcessId: cint;
begin
  Result := fpGetPid;
end;

end.
