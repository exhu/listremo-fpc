unit lr_cli_usage;

{$mode objfpc}{$H+}

interface

procedure PrintUsage;

implementation

uses
  lr_version;

procedure PrintUsage;
begin
  WriteLn('listremo ', AppVersion, ' (Free Pascal) - Offline storage cataloger');
  WriteLn;
  WriteLn('Usage: listremo [global options] <command> [command options]');
  WriteLn;
  WriteLn('Global Options:');
  WriteLn('  --db <path>               Path to SQLite database file');
  WriteLn('  --format <console|csv|html> Output format (default: console)');
  WriteLn('  --csv                     Shorthand for --format csv');
  WriteLn('  --html                    Shorthand for --format html');
  WriteLn('  -o, --output <path>       Write formatted output to a file');
  WriteLn('  --thumbs-db <path>        Thumbnail DB for HTML reports (requires --html -o)');
  WriteLn('  --thumb-size <size>       Exact thumbnail size or preset');
  WriteLn('  --thumb-format <fmt>      Exact thumbnail format (webp|jpeg|png|jxl)');
  WriteLn('  --thumbs-data-dir <path>  External thumbnail directory override');
  WriteLn('  --color <auto|always|never> ANSI color mode (default: auto)');
  WriteLn('  --full-hash               Show full 64-char SHA-256 hashes');
  WriteLn('  --busy-timeout <ms>       SQLite busy timeout in ms (default: 60000)');
  WriteLn('  -h, --help                Show this help message');
  WriteLn;
  WriteLn('Commands:');
  WriteLn('  root add <name> <path>    Register a new storage root');
  WriteLn('  root remove <name>        Remove a root and its entries');
  WriteLn('  root set-path <name> <path> Update root mount path');
  WriteLn('  root list [pattern]       List registered storage roots');
  WriteLn('  ignore <pattern> [file]   Show or add per-root ignore globs');
  WriteLn('  ignore-delete <pattern>   Clear per-root ignore globs');
  WriteLn('  sync <target|--all> [opts] Synchronize storage root(s)');
  WriteLn('  list [<target>...] [opts] List cataloged entries (alias: files)');
  WriteLn('  duplicates [<target>...]  Find duplicate files or directories');
  WriteLn('  unique [<target>...]      Find unique files or directories');
  WriteLn('  import <db> [patterns...] Import roots from another catalog');
  WriteLn('  migrate [--no-backup]     Migrate database schema to latest');
  WriteLn('  help                      Show this help message');
end;

end.
