unit lrt_cli_context;

{$mode objfpc}{$H+}

interface

uses
  lr_cli_context;

type
  TThumbContext = record
    DbCtx: TDbContext;
    CatalogDbPath: string;
    DataDir: string;
  end;

function RequireThumbsWritable(const DbCtx: TDbContext): Boolean;

implementation

uses
  lr_version;

function RequireThumbsWritable(const DbCtx: TDbContext): Boolean;
begin
  Result := RequireWritable(DbCtx, ThumbSchemaVersion, 'listremo-thumb migrate');
end;

end.
