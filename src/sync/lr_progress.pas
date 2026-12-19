unit lr_progress;

{$mode objfpc}{$H+}
{$modeswitch nestedprocvars}

interface

type
  TSyncPhase = (spScanning, spHashing, spSaving);

  TSyncProgress = record
    Phase: TSyncPhase;
    CurrentPath: string;
    FileCount: QWord;
    DirCount: QWord;
    TotalBytes: QWord;
    FileBytesHashed: QWord;
    FileBytesTotal: QWord;
  end;

  TSyncIssue = record
    Path: string;
    Message: string;
    IsDir: Boolean;
  end;
  TSyncIssueArray = array of TSyncIssue;

  TSyncProgressCallback = procedure(const Progress: TSyncProgress) is nested;
  TSyncIssueCallback = procedure(const Issue: TSyncIssue) is nested;

implementation

end.
