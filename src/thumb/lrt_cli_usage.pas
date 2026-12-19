unit lrt_cli_usage;

{$mode objfpc}{$H+}

interface

procedure PrintThumbUsage;

implementation

uses
  lr_version;

procedure PrintThumbUsage;
begin
  WriteLn('listremo-thumb ', AppVersion, ' (Free Pascal) - Media thumbnailer');
  WriteLn;
  WriteLn('Usage: listremo-thumb [global options] <command> [command options]');
  WriteLn;
  WriteLn('Global Options:');
  WriteLn('  --db <path>           Path to listremo catalog DB (read-only)');
  WriteLn('  --thumbs-db <path>    Path to thumbnails SQLite DB');
  WriteLn('  --data-dir <path>     Directory for external thumbnails');
  WriteLn('  --busy-timeout <ms>   SQLite busy timeout in ms (default: 60000)');
  WriteLn('  -h, --help            Show this help message');
  WriteLn;
  WriteLn('Commands:');
  WriteLn('  generate [<target>...] [opts]  Generate missing thumbnails');
  WriteLn('  delete [opts]                  Delete thumbnails by filter');
  WriteLn('  prune [opts]                   Remove unreferenced thumbnails & orphans');
  WriteLn('  status [--paths]               Show thumbnail DB stats and coverage');
  WriteLn('  export <sha256> [opts]         Export a single thumbnail or print path');
  WriteLn('  migrate [--no-backup]          Migrate thumbs.db schema to latest');
  WriteLn('  help                           Show this help message');
end;

end.
