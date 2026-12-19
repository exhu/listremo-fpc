program test_runner;

{$mode objfpc}{$H+}

uses
  {$IFDEF UNIX}cthreads,{$ENDIF}
  SysUtils, Classes, fpcunit, testregistry, consoletestrunner,
  lr_version, lr_os, lr_config, lr_model, lr_pattern,
  lr_sqlite, lr_db_conn, lr_db_migration, lr_db_backup, lr_db_locks, lr_db_repo,
  lr_sha256, lr_hasher, lr_scanner,
  lr_out_units, lr_out_csv, lr_out_html,
  lrt_model, lrt_dimensions, lrt_storage, lrt_db_conn, lrt_db_migration,
  lrt_db_repo;

type
  TCoreTests = class(TTestCase)
  published
    procedure TestSha256NistAndParity;
    procedure TestHasherFileAndMerkleDir;
    procedure TestPatternsAndIgnores;
    procedure TestTargetSpecAndModel;
    procedure TestDbSchemaAndMigrations;
    procedure TestSyncLocksAndBackup;
    procedure TestScannerEndToEnd;
    procedure TestThumbDimensionsAndStorage;
    procedure TestThumbsDbAndVariantPicker;
    procedure TestOutputFormatting;
  end;

function MakeTempDir(const Prefix: string): string;
begin
  Result := IncludeTrailingPathDelimiter(GetTempDir(False)) +
            Format('lrfpc_test_%s_%d_%d', [Prefix, CurrentProcessId, GetTickCount64]);
  ForceDirectories(Result);
end;

procedure WriteTextFile(const Path, Content: string);
var
  Fs: TFileStream;
begin
  ForceDirectories(ExtractFileDir(Path));
  Fs := TFileStream.Create(Path, fmCreate);
  try
    if Length(Content) > 0 then
      Fs.WriteBuffer(Content[1], Length(Content));
  finally
    Fs.Free;
  end;
end;

procedure RemoveDirRecursive(const Dir: string);
var
  Sr: TSearchRec;
  Full: string;
begin
  if not DirectoryExists(Dir) then
    Exit;
  if FindFirst(IncludeTrailingPathDelimiter(Dir) + '*', faAnyFile, Sr) = 0 then
  begin
    try
      repeat
        if (Sr.Name = '.') or (Sr.Name = '..') then
          Continue;
        Full := IncludeTrailingPathDelimiter(Dir) + Sr.Name;
        if (Sr.Attr and faDirectory) <> 0 then
          RemoveDirRecursive(Full)
        else
          DeleteFile(Full);
      until FindNext(Sr) <> 0;
    finally
      FindClose(Sr);
    end;
  end;
  RemoveDir(Dir);
end;

procedure TCoreTests.TestSha256NistAndParity;
const
  EmptySha = 'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855';
  AbcSha   = 'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad';
  LongInput = 'abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq';
  LongSha  = '248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1';
begin
  AssertEquals('Pure empty', EmptySha, Sha256StringPurePascal(''));
  AssertEquals('Pure abc', AbcSha, Sha256StringPurePascal('abc'));
  AssertEquals('Pure long', LongSha, Sha256StringPurePascal(LongInput));

  AssertEquals('Auto empty', EmptySha, Sha256String(''));
  AssertEquals('Auto abc', AbcSha, Sha256String('abc'));
  AssertEquals('Auto long', LongSha, Sha256String(LongInput));
end;

procedure TCoreTests.TestHasherFileAndMerkleDir;
var
  Tmp, FPath: string;
  H1, H2: string;
  FH: TFileHasher;
  C1, C2: TChildRecordArray;
  R1, R2: TDirectoryHashResult;
begin
  AssertEquals(EmptyHash, HashFile('/dev/null', 0));
  Tmp := MakeTempDir('hasher');
  try
    FPath := Tmp + '/test.txt';
    WriteTextFile(FPath, 'hello listremo'#10);
    H1 := HashFile(FPath, 15);
    AssertEquals(64, Length(H1));

    FH := TFileHasher.Create(8);
    H2 := FH.HashFile(FPath, 15);
    AssertEquals(H1, H2);
    AssertEquals(EmptyHash, FH.HashFile('/dev/null', 0));

    SetLength(C1, 0);
    R1 := HashDirectory(C1);
    AssertEquals(EmptyHash, R1.Sha256);
    AssertEquals(QWord(0), R1.TotalSize);

    SetLength(C1, 3);
    C1[0].Name := 'b.txt'; C1[0].IsDir := False; C1[0].Sha256 := 'hb'; C1[0].Size := 20;
    C1[1].Name := 'a.txt'; C1[1].IsDir := False; C1[1].Sha256 := 'ha'; C1[1].Size := 10;
    C1[2].Name := 'sub';   C1[2].IsDir := True;  C1[2].Sha256 := 'hs'; C1[2].Size := 50;

    SetLength(C2, 3);
    C2[0] := C1[2];
    C2[1] := C1[1];
    C2[2] := C1[0];

    R1 := HashDirectory(C1);
    R2 := HashDirectory(C2);
    AssertEquals(R1.Sha256, R2.Sha256);
    AssertEquals(QWord(80), R1.TotalSize);
    AssertEquals(64, Length(R1.Sha256));
  finally
    RemoveDirRecursive(Tmp);
  end;
end;

procedure TCoreTests.TestPatternsAndIgnores;
var
  Globs: TStringArray;
begin
  AssertTrue(HasPatternWildcard('abc%'));
  AssertFalse(HasPatternWildcard('abc\%def'));
  AssertTrue(HasPatternWildcard('abc\\%def'));
  AssertTrue(HasGlobWildcard('photos/*.jpg'));
  AssertFalse(HasGlobWildcard('normal_name'));

  AssertEquals('100%done', UnescapePatternEscapes('100\%done'));
  AssertEquals('photo\_1.jpg', UserPatternToLike('photo_1.jpg'));
  AssertEquals('100\%\_done\\', EscapeLikeLiteral('100%_done\'));

  Globs := ParseIgnorePatterns('  *~  '#10#10'#*#'#13#10'*~ '#10'  build/ '#10);
  AssertEquals(3, Length(Globs));
  AssertEquals('*~', Globs[0]);
  AssertEquals('#*#', Globs[1]);
  AssertEquals('build/', Globs[2]);

  AssertTrue(MatchesIgnoreList('abc.d~', False, Globs));
  AssertTrue(MatchesIgnoreList('sub/abc.d~', False, Globs));
  AssertFalse(MatchesIgnoreList('abc.d', False, Globs));
  AssertTrue(MatchesIgnoreList('build', True, Globs));
  AssertFalse(MatchesIgnoreList('build', False, Globs));
  AssertFalse(MatchesIgnoreList('.', True, Globs));
end;

procedure TCoreTests.TestTargetSpecAndModel;
var
  Spec: TTargetSpec;
  Parent, Name: string;
begin
  Spec := TTargetSpec.Parse('backup1:/photos/2023/');
  AssertEquals('backup1', Spec.RootName);
  AssertEquals('photos/2023', Spec.Subpath);
  AssertTrue(Spec.HasSubpath);

  Spec := TTargetSpec.Parse(':/docs', True);
  AssertEquals('*', Spec.RootName);
  AssertEquals('docs', Spec.Subpath);
  AssertTrue(Spec.HasSubpath);

  DeriveEntryPath('.', Parent, Name);
  AssertEquals('', Parent);
  AssertEquals('.', Name);

  DeriveEntryPath('a/b/c.txt', Parent, Name);
  AssertEquals('a/b', Parent);
  AssertEquals('c.txt', Name);

  AssertTrue(CheckRootNameError('bad:name') <> '');
  AssertEquals('', CheckRootNameError('good_name'));
end;

procedure TCoreTests.TestDbSchemaAndMigrations;
var
  Res: TDbOpenResult;
  Db: TSqliteDatabase;
begin
  Res := OpenDatabaseChecked(':memory:');
  try
    AssertFalse(Res.IsReadOnly);
    AssertEquals(SchemaVersion, Res.DbSchemaVersion);
    AssertEquals(SchemaVersion, ReadDbSchemaVersion(Res.Db));
    AssertEquals(AppVersion, Res.Db.OneString(
      'SELECT app_version FROM version ORDER BY id DESC LIMIT 1;'
    ));
  finally
    Res.Db.Free;
  end;

  // Legacy v0 -> v4 migration
  Db := OpenRawConnection(':memory:');
  try
    Db.Exec(
      'CREATE TABLE roots (id INTEGER PRIMARY KEY AUTOINCREMENT, ' +
      'name TEXT NOT NULL UNIQUE, path TEXT NOT NULL, ' +
      'created_at INTEGER NOT NULL, last_sync INTEGER);'
    );
    Db.Exec('INSERT INTO roots (name, path, created_at) VALUES (''r0'', ''/mnt/r0'', 1600000000);');
    Db.Exec('PRAGMA query_only = ON;');
    MigrateDatabase(Db, 0);
    AssertEquals(SchemaVersion, ReadDbSchemaVersion(Db));
    AssertEquals(Int64(1600000000), Db.OneInt64(
      'SELECT creation_date FROM version ORDER BY id ASC LIMIT 1;'
    ));
  finally
    Db.Free;
  end;
end;

procedure TCoreTests.TestSyncLocksAndBackup;
var
  Tmp, SrcPath, BkpPath: string;
  Res: TDbOpenResult;
  RootRepo: TRootRepository;
  LockRepo: TSyncLockRepository;
  RootId: Int64;
  Req, Existing: TSyncLockInfo;
begin
  Tmp := MakeTempDir('lockbkp');
  try
    SrcPath := Tmp + '/src.db';
    BkpPath := Tmp + '/bkp.db';
    Res := OpenDatabaseChecked(SrcPath);
    try
      RootRepo := TRootRepository.Create(Res.Db);
      RootId := RootRepo.AddRoot('r1', Tmp);

      LockRepo := TSyncLockRepository.Create(Res.Db);
      Req.RootId := RootId;
      Req.Pid := CurrentProcessId;
      Req.HostName := 'testhost';
      Req.StartedAt := 1700000000;
      AssertTrue(LockRepo.AcquireLock(Req, Existing));
      AssertFalse(LockRepo.AcquireLock(Req, Existing));
      AssertEquals(Req.Pid, Existing.Pid);
      AssertTrue(LockRepo.ReleaseLock(RootId, Req.Pid, 'testhost'));
      AssertTrue(LockRepo.AcquireLock(Req, Existing));
      AssertTrue(LockRepo.BreakLock(RootId));

      WriteDatabaseBackup(Res.Db, BkpPath);
      AssertTrue(FileExists(BkpPath));
    finally
      Res.Db.Free;
    end;
  finally
    RemoveDirRecursive(Tmp);
  end;
end;

procedure TCoreTests.TestScannerEndToEnd;
var
  Tmp, RootDir: string;
  Res: TDbOpenResult;
  RootRepo: TRootRepository;
  EntryRepo: TEntryRepository;
  Root: TRoot;
  Opts: TSyncOptions;
  SyncRes: TSyncResult;
  Entries: TEntryArray;
  Filter: TListEntriesFilter;
begin
  Tmp := MakeTempDir('scanner');
  try
    RootDir := Tmp + '/data';
    WriteTextFile(RootDir + '/a.txt', 'alpha');
    WriteTextFile(RootDir + '/sub/b.txt', 'beta');
    WriteTextFile(RootDir + '/skip.tmp~', 'ignored');

    Res := OpenDatabaseChecked(':memory:');
    try
      RootRepo := TRootRepository.Create(Res.Db);
      RootRepo.AddRoot('r1', RootDir);
      AssertTrue(RootRepo.FindByName('r1', Root));
      RootRepo.AddIgnorePatterns(Root.Id, TStringArray.Create('*~'));

      Opts := DefaultSyncOptions;
      SyncRes := SyncRoot(Res.Db, Root, Opts);
      AssertEquals(QWord(2), SyncRes.FileCount);
      AssertEquals(QWord(1), SyncRes.DirCount);
      AssertEquals(2, Length(SyncRes.AddedPaths));
      AssertEquals(1, Length(SyncRes.IgnoredPaths));

      // Incremental second sync reuses hashes
      SyncRes := SyncRoot(Res.Db, Root, Opts);
      AssertEquals(QWord(2), SyncRes.ReusedHashes);
      AssertEquals(0, Length(SyncRes.AddedPaths));

      // List entries
      EntryRepo := TEntryRepository.Create(Res.Db);
      Filter := Default(TListEntriesFilter);
      Filter.TypeFilter := etFile;
      Entries := EntryRepo.ListEntriesByRootId(Root.Id, Filter);
      AssertEquals(2, Length(Entries));
    finally
      Res.Db.Free;
    end;
  finally
    RemoveDirRecursive(Tmp);
  end;
end;

procedure TCoreTests.TestThumbDimensionsAndStorage;
var
  Png, Jpg, Vp8: TBytes;
  Dims: TImageDimensions;
  Tmp, DataDir, Rel, Full: string;
  Hash: string;
  Payload: TBytes;
  Pruned: SizeUInt;
begin
  Png := TBytes.Create(
    $89, Ord('P'), Ord('N'), Ord('G'), $0D, $0A, $1A, $0A,
    0, 0, 0, 13, Ord('I'), Ord('H'), Ord('D'), Ord('R'),
    0, 0, $01, $00, 0, 0, $00, $80
  );
  Dims := ParseImageDimensions(Png, tfPng);
  AssertEquals(Cardinal(256), Dims.Width);
  AssertEquals(Cardinal(128), Dims.Height);

  Jpg := TBytes.Create(
    $FF, $D8, $FF, $C0, $00, $07, $08, $00, $C8, $01, $2C
  );
  Dims := ParseImageDimensions(Jpg, tfJpeg);
  AssertEquals(Cardinal(300), Dims.Width);
  AssertEquals(Cardinal(200), Dims.Height);

  SetLength(Vp8, 30);
  Vp8[0] := Ord('R'); Vp8[1] := Ord('I'); Vp8[2] := Ord('F'); Vp8[3] := Ord('F');
  Vp8[8] := Ord('W'); Vp8[9] := Ord('E'); Vp8[10] := Ord('B'); Vp8[11] := Ord('P');
  Vp8[12] := Ord('V'); Vp8[13] := Ord('P'); Vp8[14] := Ord('8'); Vp8[15] := Ord(' ');
  Vp8[26] := 64; Vp8[28] := 48;
  Dims := ParseImageDimensions(Vp8, tfWebp);
  AssertEquals(Cardinal(64), Dims.Width);
  AssertEquals(Cardinal(48), Dims.Height);

  Hash := 'abcdef0123456789abcdef0123456789abcdef0123456789abcdef0123456789';
  Rel := BuildThumbRelPath(Hash, 256, tfWebp);
  AssertEquals('256/webp/ab/cd/' + Hash + '.webp', Rel);

  Tmp := MakeTempDir('tstore');
  try
    DataDir := Tmp + '/data';
    Full := ResolveExternalPath(DataDir, Rel);
    Payload := TBytes.Create(1, 2, 3, 4, 5);
    WriteFileAtomic(Full, Payload);
    AssertTrue(FileExists(Full));
    AssertTrue(RemoveExternalFile(Full));
    Pruned := PruneEmptyParentDirs(ExtractFileDir(Full), DataDir);
    AssertEquals(SizeUInt(4), Pruned);
    AssertTrue(DirectoryExists(DataDir));
  finally
    RemoveDirRecursive(Tmp);
  end;
end;

procedure TCoreTests.TestThumbsDbAndVariantPicker;
var
  Res: TDbOpenResult;
  Variants: TThumbVariantArray;
  Best: TThumbVariant;
begin
  Res := OpenThumbsDatabaseChecked(':memory:');
  try
    AssertFalse(Res.IsReadOnly);
    AssertEquals(ThumbSchemaVersion, Res.DbSchemaVersion);
  finally
    Res.Db.Free;
  end;

  SetLength(Variants, 3);
  Variants[0].MaxSize := 128; Variants[0].Format := tfWebp;
  Variants[1].MaxSize := 384; Variants[1].Format := tfJpeg;
  Variants[2].MaxSize := 384; Variants[2].Format := tfWebp;
  // Tie between 128 and 384 relative to 256 -> prefers larger (384) and webp > jpeg
  Best := PickBestThumbVariant(Variants, 256);
  AssertEquals(Cardinal(384), Best.MaxSize);
  AssertTrue(Best.Format = tfWebp);
end;

procedure TCoreTests.TestOutputFormatting;
begin
  AssertEquals('500 B', FormatSizeHuman(500));
  AssertEquals('1.00 KiB', FormatSizeHuman(1024));
  AssertEquals('1.00 MiB', FormatSizeHuman(1048576));
  AssertEquals('0', FormatHash('0', False));
  AssertEquals('e3b0c44298fc', FormatHash('e3b0c44298fc1c149afbf4c8996fb924', False));
  AssertEquals('simple', EscapeCsvField('simple'));
  AssertEquals('"with,comma"', EscapeCsvField('with,comma'));
  AssertEquals('"with""quote"', EscapeCsvField('with"quote'));
  AssertEquals('&lt;a&amp;b&gt;', EscapeHtml('<a&b>'));
end;

var
  Application: TTestRunner;
begin
  RegisterTest(TCoreTests);
  Application := TTestRunner.Create(nil);
  try
    Application.Initialize;
    Application.Title := 'listremo-fpc unit tests';
    Application.Run;
  finally
    Application.Free;
  end;
end.
