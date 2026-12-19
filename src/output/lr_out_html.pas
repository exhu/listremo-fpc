unit lr_out_html;

{$mode objfpc}{$H+}

interface

uses
  lr_model, lr_out_options, lr_out_thumbs;

function EscapeHtml(const S: string): string;
procedure PrintHtmlRoots(
  const Summaries: TRootSummaryArray;
  const Opts: TOutputOptions;
  var OutF: TextFile
);
procedure PrintHtmlEntries(
  const Entries: TEntryArray;
  const Opts: TOutputOptions;
  var OutF: TextFile;
  ThumbExporter: THtmlThumbExporter = nil
);
procedure PrintHtmlDuplicates(
  const Groups: TDuplicateGroupArray;
  const Opts: TOutputOptions;
  var OutF: TextFile;
  ThumbExporter: THtmlThumbExporter = nil
);
procedure PrintHtmlUnique(
  const Entries: TEntryArray;
  const Opts: TOutputOptions;
  var OutF: TextFile;
  ThumbExporter: THtmlThumbExporter = nil
);

implementation

uses
  SysUtils, Classes, Generics.Collections,
  lr_assets, lr_out_units;

type
  TTreeNode = class
  public
    Name: string;
    HasEntry: Boolean;
    Entry: TEntry;
    Children: TList;
    ChildMap: specialize TDictionary<string, TTreeNode>;
    constructor Create(const AName: string);
    destructor Destroy; override;
    function GetOrCreateChild(const ChildName: string): TTreeNode;
  end;

constructor TTreeNode.Create(const AName: string);
begin
  inherited Create;
  Name := AName;
  HasEntry := False;
  Children := TList.Create;
  ChildMap := specialize TDictionary<string, TTreeNode>.Create;
end;

destructor TTreeNode.Destroy;
var
  I: Integer;
begin
  for I := 0 to Children.Count - 1 do
    TTreeNode(Children[I]).Free;
  Children.Free;
  ChildMap.Free;
  inherited Destroy;
end;

function TTreeNode.GetOrCreateChild(const ChildName: string): TTreeNode;
begin
  if not ChildMap.TryGetValue(ChildName, Result) then
  begin
    Result := TTreeNode.Create(ChildName);
    ChildMap.Add(ChildName, Result);
    Children.Add(Result);
  end;
end;

function EscapeHtml(const S: string): string;
var
  I, OutLen: SizeInt;
  NeedsEsc: Boolean;
  procedure PutStr(const T: string);
  var
    K: SizeInt;
  begin
    for K := 1 to Length(T) do
    begin
      Inc(OutLen);
      Result[OutLen] := T[K];
    end;
  end;
begin
  NeedsEsc := False;
  for I := 1 to Length(S) do
    if (S[I] = '&') or (S[I] = '<') or (S[I] = '>') or
       (S[I] = '"') or (S[I] = '''') then
    begin
      NeedsEsc := True;
      Break;
    end;
  if not NeedsEsc then
    Exit(S);

  SetLength(Result, Length(S) * 6);
  OutLen := 0;
  for I := 1 to Length(S) do
  begin
    case S[I] of
      '&':  PutStr('&amp;');
      '<':  PutStr('&lt;');
      '>':  PutStr('&gt;');
      '"':  PutStr('&quot;');
      '''': PutStr('&#39;');
    else
      Inc(OutLen);
      Result[OutLen] := S[I];
    end;
  end;
  SetLength(Result, OutLen);
end;

procedure WriteHtmlDocHeader(var OutF: TextFile; const Title: string);
begin
  WriteLn(OutF, '<!DOCTYPE html>');
  WriteLn(OutF, '<html lang="en">');
  WriteLn(OutF, '<head>');
  WriteLn(OutF, '  <meta charset="utf-8">');
  WriteLn(OutF, '  <meta name="viewport" content="width=device-width, initial-scale=1">');
  WriteLn(OutF, '  <title>', EscapeHtml(Title), '</title>');
  WriteLn(OutF, '  <style>');
  WriteLn(OutF, GetReportCss);
  WriteLn(OutF, '  </style>');
  WriteLn(OutF, '</head>');
  WriteLn(OutF, '<body>');
  WriteLn(OutF, '  <div class="container">');
end;

procedure WritePageHeader(
  var OutF: TextFile;
  const Heading, Badge: string;
  ShowControls: Boolean
);
begin
  WriteLn(OutF, '    <header class="page-header">');
  WriteLn(OutF, '      <div class="header-top">');
  WriteLn(OutF, '        <h1>', EscapeHtml(Heading), '</h1>');
  WriteLn(OutF, '        <span class="badge">', EscapeHtml(Badge), '</span>');
  WriteLn(OutF, '      </div>');
  if ShowControls then
  begin
    WriteLn(OutF, '      <div class="controls">');
    WriteLn(OutF, '        <button type="button" id="expand-all">Expand All</button>');
    WriteLn(OutF, '        <button type="button" id="collapse-all">Collapse All</button>');
    WriteLn(OutF, '      </div>');
  end;
  WriteLn(OutF, '    </header>');
end;

procedure WriteHtmlDocFooter(var OutF: TextFile);
begin
  WriteLn(OutF, '  </div>');
  WriteLn(OutF, '  <script>');
  WriteLn(OutF, GetReportJs);
  WriteLn(OutF, '  </script>');
  WriteLn(OutF, '</body>');
  WriteLn(OutF, '</html>');
end;

procedure RenderThumbHtml(
  var OutF: TextFile;
  ThumbExporter: THtmlThumbExporter;
  const Sha256, AltName: string
);
var
  Exp: TExportedThumb;
begin
  if ThumbExporter = nil then
    Exit;
  if not ThumbExporter.TryExport(Sha256, Exp) then
    Exit;
  Write(OutF,
    '<a class="thumb-link" href="', EscapeHtml(Exp.Href),
    '" target="_blank" rel="noopener">' +
    '<img class="thumb-img" loading="lazy" src="', EscapeHtml(Exp.Href),
    '" alt="', EscapeHtml(AltName), '"'
  );
  if (Exp.Width > 0) and (Exp.Height > 0) then
    Write(OutF, Format(' width="%d" height="%d"', [Exp.Width, Exp.Height]));
  Write(OutF, '></a>');
end;

procedure RenderTreeNode(
  Node: TTreeNode;
  const Opts: TOutputOptions;
  var OutF: TextFile;
  ThumbExporter: THtmlThumbExporter
);
var
  I: Integer;
  IsDirNode: Boolean;
  SizeStr, DateStr, HashStr: string;
begin
  IsDirNode := (Node.Children.Count > 0) or (Node.HasEntry and Node.Entry.IsDir);
  if IsDirNode then
  begin
    WriteLn(OutF, '<li class="tree-dir">');
    WriteLn(OutF, '<details open>');
    Write(OutF, '<summary><span class="dir-name">', EscapeHtml(Node.Name), '/</span>');
    if Node.HasEntry then
    begin
      SizeStr := FormatSizeHuman(Node.Entry.Size);
      DateStr := FormatUnixTime(Node.Entry.Mtime);
      HashStr := FormatHash(Node.Entry.Sha256, Opts.FullHash);
      Write(OutF,
        ' <span class="meta size">', EscapeHtml(SizeStr), '</span>',
        ' <span class="meta date">', EscapeHtml(DateStr), '</span>',
        ' <span class="meta hash" title="', EscapeHtml(Node.Entry.Sha256), '">',
        EscapeHtml(HashStr), '</span>'
      );
    end;
    WriteLn(OutF, '</summary>');
    if Node.Children.Count > 0 then
    begin
      WriteLn(OutF, '<ul class="tree-list">');
      for I := 0 to Node.Children.Count - 1 do
        RenderTreeNode(TTreeNode(Node.Children[I]), Opts, OutF, ThumbExporter);
      WriteLn(OutF, '</ul>');
    end;
    WriteLn(OutF, '</details>');
    WriteLn(OutF, '</li>');
  end
  else
  begin
    Write(OutF, '<li class="tree-file">');
    if Node.HasEntry then
      RenderThumbHtml(OutF, ThumbExporter, Node.Entry.Sha256, Node.Name);
    Write(OutF, '<span class="file-name">', EscapeHtml(Node.Name), '</span>');
    if Node.HasEntry then
    begin
      SizeStr := FormatSizeHuman(Node.Entry.Size);
      DateStr := FormatUnixTime(Node.Entry.Mtime);
      HashStr := FormatHash(Node.Entry.Sha256, Opts.FullHash);
      Write(OutF,
        ' <span class="meta size">', EscapeHtml(SizeStr), '</span>',
        ' <span class="meta date">', EscapeHtml(DateStr), '</span>',
        ' <span class="meta hash" title="', EscapeHtml(Node.Entry.Sha256), '">',
        EscapeHtml(HashStr), '</span>'
      );
    end;
    WriteLn(OutF, '</li>');
  end;
end;

procedure RenderEntryTrees(
  const Entries: TEntryArray;
  const Opts: TOutputOptions;
  var OutF: TextFile;
  ThumbExporter: THtmlThumbExporter
);
var
  RootOrder: TStringList;
  RootMap: specialize TDictionary<string, TTreeNode>;
  I, J: SizeInt;
  RName: string;
  RootNode, Cur: TTreeNode;
  Parts: TStringArray;
begin
  RootOrder := TStringList.Create;
  RootMap := specialize TDictionary<string, TTreeNode>.Create;
  try
    for I := 0 to High(Entries) do
    begin
      RName := Entries[I].RootName;
      if RName = '' then
        RName := '(root)';
      if not RootMap.TryGetValue(RName, RootNode) then
      begin
        RootNode := TTreeNode.Create(RName);
        RootMap.Add(RName, RootNode);
        RootOrder.Add(RName);
      end;

      if (Entries[I].RelPath = '.') or (Entries[I].RelPath = '') then
      begin
        RootNode.HasEntry := True;
        RootNode.Entry := Entries[I];
        Continue;
      end;

      Parts := Entries[I].RelPath.Split(['/']);
      Cur := RootNode;
      for J := 0 to High(Parts) do
      begin
        if Parts[J] = '' then
          Continue;
        Cur := Cur.GetOrCreateChild(Parts[J]);
      end;
      Cur.HasEntry := True;
      Cur.Entry := Entries[I];
    end;

    for I := 0 to RootOrder.Count - 1 do
    begin
      RootNode := RootMap[RootOrder[I]];
      WriteLn(OutF, '<section class="root-section">');
      WriteLn(OutF, '<details open>');
      WriteLn(OutF, '<summary class="root-summary">', EscapeHtml(RootNode.Name), ':/</summary>');
      WriteLn(OutF, '<ul class="tree-list">');
      for J := 0 to RootNode.Children.Count - 1 do
        RenderTreeNode(TTreeNode(RootNode.Children[J]), Opts, OutF, ThumbExporter);
      WriteLn(OutF, '</ul>');
      WriteLn(OutF, '</details>');
      WriteLn(OutF, '</section>');
    end;
  finally
    for I := 0 to RootOrder.Count - 1 do
      RootMap[RootOrder[I]].Free;
    RootMap.Free;
    RootOrder.Free;
  end;
end;

procedure PrintHtmlRoots(
  const Summaries: TRootSummaryArray;
  const Opts: TOutputOptions;
  var OutF: TextFile
);
var
  I: SizeInt;
begin
  WriteHtmlDocHeader(OutF, 'listremo - Roots');
  WritePageHeader(
    OutF, 'Storage Roots', Format('%d root(s)', [Length(Summaries)]), False
  );

  if Length(Summaries) = 0 then
    WriteLn(OutF, '  <p class="empty">No storage roots registered.</p>')
  else
  begin
    WriteLn(OutF, '  <table class="roots-table">');
    WriteLn(OutF, '    <thead><tr><th>Name</th><th>Path</th><th>Last Sync</th>' +
                  '<th>Files</th><th>Dirs</th><th>Size</th><th>Free</th></tr></thead>');
    WriteLn(OutF, '    <tbody>');
    for I := 0 to High(Summaries) do
    begin
      WriteLn(OutF,
        '      <tr>' +
        '<td>' + EscapeHtml(Summaries[I].Root.Name) + '</td>' +
        '<td>' + EscapeHtml(Summaries[I].Root.Path) + '</td>' +
        '<td>' + EscapeHtml(FormatLastSync(
          Summaries[I].Root.LastSync, Summaries[I].Root.HasLastSync
        )) + '</td>' +
        '<td>' + IntToStr(Summaries[I].FileCount) + '</td>' +
        '<td>' + IntToStr(Summaries[I].DirCount) + '</td>' +
        '<td>' + EscapeHtml(FormatSizeHuman(Summaries[I].TotalSize)) + '</td>' +
        '<td>' + EscapeHtml(FormatFreeSpace(
          Summaries[I].Root.FreeSpace, Summaries[I].Root.HasFreeSpace
        )) + '</td>' +
        '</tr>'
      );
    end;
    WriteLn(OutF, '    </tbody>');
    WriteLn(OutF, '  </table>');
  end;

  WriteHtmlDocFooter(OutF);
end;

procedure PrintHtmlEntries(
  const Entries: TEntryArray;
  const Opts: TOutputOptions;
  var OutF: TextFile;
  ThumbExporter: THtmlThumbExporter
);
var
  Stats: TEntryStats;
  Badge: string;
begin
  WriteHtmlDocHeader(OutF, 'listremo - Entries');
  Stats := CountEntries(Entries);
  Badge := Format(
    '%d files, %d dirs (%s)',
    [Stats.FileCount, Stats.DirCount, FormatSizeHuman(Stats.TotalSize)]
  );
  WritePageHeader(OutF, 'Catalog Entries', Badge, True);

  if Length(Entries) = 0 then
    WriteLn(OutF, '  <p class="empty">No entries found.</p>')
  else
    RenderEntryTrees(Entries, Opts, OutF, ThumbExporter);

  WriteHtmlDocFooter(OutF);
end;

procedure PrintHtmlDuplicates(
  const Groups: TDuplicateGroupArray;
  const Opts: TOutputOptions;
  var OutF: TextFile;
  ThumbExporter: THtmlThumbExporter
);
var
  Stats: TDuplicateStats;
  Badge: string;
  I, J: SizeInt;
begin
  WriteHtmlDocHeader(OutF, 'listremo - Duplicates');
  Stats := SummarizeDuplicates(Groups);
  Badge := Format(
    '%d groups, %d duplicate copies (%s)',
    [
      Stats.GroupCount,
      Stats.DuplicateCopies,
      FormatSizeHuman(Stats.DuplicateBytes)
    ]
  );
  WritePageHeader(OutF, 'Duplicate Entries', Badge, True);

  if Length(Groups) = 0 then
    WriteLn(OutF, '  <p class="empty">No duplicate entries found.</p>')
  else
  begin
    for I := 0 to High(Groups) do
    begin
      WriteLn(OutF, '<section class="dup-group">');
      WriteLn(OutF, '<details open>');
      Write(OutF, '<summary>');
      if not Groups[I].IsDir then
        RenderThumbHtml(OutF, ThumbExporter, Groups[I].Sha256, Groups[I].Sha256);
      WriteLn(OutF,
        Format('Group %d: [%s] %s (%d copies) ',
          [
            I + 1,
            FormatEntryType(Groups[I].IsDir),
            EscapeHtml(FormatSizeHuman(Groups[I].Size)),
            Length(Groups[I].Entries)
          ]
        ) +
        '<span class="meta hash" title="' + EscapeHtml(Groups[I].Sha256) + '">' +
        EscapeHtml(FormatHash(Groups[I].Sha256, Opts.FullHash)) +
        '</span></summary>'
      );
      WriteLn(OutF, '<ul class="dup-list">');
      for J := 0 to High(Groups[I].Entries) do
      begin
        WriteLn(OutF,
          '  <li><span class="meta date">' +
          EscapeHtml(FormatUnixTime(Groups[I].Entries[J].Mtime)) +
          '</span> ' +
          EscapeHtml(Groups[I].Entries[J].FullPath) +
          '</li>'
        );
      end;
      WriteLn(OutF, '</ul>');
      WriteLn(OutF, '</details>');
      WriteLn(OutF, '</section>');
    end;
  end;

  WriteHtmlDocFooter(OutF);
end;

procedure PrintHtmlUnique(
  const Entries: TEntryArray;
  const Opts: TOutputOptions;
  var OutF: TextFile;
  ThumbExporter: THtmlThumbExporter
);
var
  Stats: TEntryStats;
  Badge: string;
begin
  WriteHtmlDocHeader(OutF, 'listremo - Unique Entries');
  Stats := CountEntries(Entries);
  Badge := Format(
    '%d unique (%d files, %d dirs, %s)',
    [
      Length(Entries),
      Stats.FileCount,
      Stats.DirCount,
      FormatSizeHuman(Stats.TotalSize)
    ]
  );
  WritePageHeader(OutF, 'Unique Entries', Badge, True);

  if Length(Entries) = 0 then
    WriteLn(OutF, '  <p class="empty">No unique entries found.</p>')
  else
    RenderEntryTrees(Entries, Opts, OutF, ThumbExporter);

  WriteHtmlDocFooter(OutF);
end;

end.
