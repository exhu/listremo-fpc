unit lr_assets;

{$mode objfpc}{$H+}

interface

function GetReportCss: string;
function GetReportJs: string;

implementation

{$I report_css.inc}
{$I report_js.inc}

function GetReportCss: string;
begin
  SetString(Result, PAnsiChar(@ReportCssBytes[0]), Length(ReportCssBytes));
end;

function GetReportJs: string;
begin
  SetString(Result, PAnsiChar(@ReportJsBytes[0]), Length(ReportJsBytes));
end;

end.
