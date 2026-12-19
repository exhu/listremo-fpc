unit lr_db_sql;

{$mode objfpc}{$H+}

interface

uses
  ctypes, lr_model, lr_pattern, lr_sqlite;

const
  EntrySelectSql =
    'SELECT ' +
    '  e.id, e.root_id, r.name AS root_name, e.rel_path, ' +
    '  e.is_dir, e.size, e.mtime, e.sha256 ' +
    'FROM entries e ' +
    'JOIN roots r ON r.id = e.root_id';

  EntryColumnsSql =
    'root_id, rel_path, parent_path, name, is_dir, size, mtime, sha256';

  EntryUpsertConflictSql =
    'ON CONFLICT(root_id, rel_path) DO UPDATE SET ' +
    '  parent_path = excluded.parent_path, ' +
    '  name = excluded.name, ' +
    '  is_dir = excluded.is_dir, ' +
    '  size = excluded.size, ' +
    '  mtime = excluded.mtime, ' +
    '  sha256 = excluded.sha256;';

function BuildEntryUpsertSql(const TableName: string): string;
function BuildPatternMatchSql(const Column: string; UseGlob: Boolean): string;
procedure BindPatternMatch(
  Stmt: TSqliteStatement;
  var Idx: cint;
  const Pat: TNamePattern
);
function BuildTypeFilterSql(
  TypeFilter: TEntryType;
  const EntryPrefix: string
): string;
function BuildSubpathSql(
  const Subpath: string;
  UseGlob: Boolean;
  const EntryPrefix: string
): string;
procedure BindSubpath(
  Stmt: TSqliteStatement;
  var Idx: cint;
  const Subpath: string;
  UseGlob: Boolean
);
function BuildEntrySortSql(
  SortField: TSortField;
  IncludeRootName: Boolean
): string;

implementation

function BuildEntryUpsertSql(const TableName: string): string;
begin
  Result := 'INSERT INTO ' + TableName + ' (' + EntryColumnsSql + ') ' +
    'VALUES (?, ?, ?, ?, ?, ?, ?, ?) ' + EntryUpsertConflictSql;
end;

function BuildPatternMatchSql(const Column: string; UseGlob: Boolean): string;
begin
  if UseGlob then
    Result := Column + ' GLOB ?'
  else
    Result := Column + ' LIKE ? ESCAPE ''\''';
end;

procedure BindPatternMatch(
  Stmt: TSqliteStatement;
  var Idx: cint;
  const Pat: TNamePattern
);
begin
  Stmt.BindText(Idx, Pat.ToSqlPattern);
  Inc(Idx);
end;

function BuildTypeFilterSql(
  TypeFilter: TEntryType;
  const EntryPrefix: string
): string;
begin
  case TypeFilter of
    etFile: Result := ' AND ' + EntryPrefix + 'is_dir = 0';
    etDir:  Result := ' AND ' + EntryPrefix + 'is_dir = 1';
  else
    Result := '';
  end;
end;

function BuildSubpathSql(
  const Subpath: string;
  UseGlob: Boolean;
  const EntryPrefix: string
): string;
var
  MatchExpr: string;
begin
  MatchExpr := BuildPatternMatchSql(EntryPrefix + 'rel_path', UseGlob);
  if IsWildcardPattern(Subpath, UseGlob) then
    Result := MatchExpr
  else
    Result := '(' + EntryPrefix + 'rel_path = ? OR ' + MatchExpr + ')';
end;

procedure BindSubpath(
  Stmt: TSqliteStatement;
  var Idx: cint;
  const Subpath: string;
  UseGlob: Boolean
);
var
  Unescaped: string;
begin
  if UseGlob then
  begin
    if IsWildcardPattern(Subpath, True) then
    begin
      Stmt.BindText(Idx, Subpath);
      Inc(Idx);
    end
    else
    begin
      Stmt.BindText(Idx, Subpath);
      Inc(Idx);
      Stmt.BindText(Idx, Subpath + '/*');
      Inc(Idx);
    end;
  end
  else
  begin
    if IsWildcardPattern(Subpath, False) then
    begin
      Stmt.BindText(Idx, UserPatternToLike(Subpath));
      Inc(Idx);
    end
    else
    begin
      Unescaped := UnescapePatternEscapes(Subpath);
      Stmt.BindText(Idx, Unescaped);
      Inc(Idx);
      Stmt.BindText(Idx, EscapeLikeLiteral(Unescaped) + '/%');
      Inc(Idx);
    end;
  end;
end;

function BuildEntrySortSql(
  SortField: TSortField;
  IncludeRootName: Boolean
): string;
var
  RootOrder: string;
begin
  if IncludeRootName then
    RootOrder := 'r.name ASC, '
  else
    RootOrder := '';
  case SortField of
    sfSize:  Result := ' ORDER BY e.size DESC, ' + RootOrder + 'e.rel_path ASC';
    sfMtime: Result := ' ORDER BY e.mtime DESC, ' + RootOrder + 'e.rel_path ASC';
  else
    Result := ' ORDER BY ' + RootOrder + 'e.rel_path ASC';
  end;
end;

end.
