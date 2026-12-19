# Architecture Map (`listremo-fpc`)

## 1. System Overview & Tech Stack
- `listremo-fpc` is a drop-in Free Pascal rewrite of `listremo` and
  `listremo-thumb` (`{$mode objfpc}{$H+}` on FPC 3.2.2+).
- Persists catalog state in `listremo.db` (schema v4) and thumbnails in
  `thumbs.db` (schema v1) + optional sharded `thumbs_data/`.
- Links `libsqlite3` dynamically via a thin `sqlite3dyn` wrapper
  (`lr_sqlite.pas`) and uses dynamic OpenSSL `libcrypto` SHA-256 with a
  pure-Pascal FIPS 180-4 fallback (`lr_sha256.pas`).

## 2. Source Tree & Module Responsibilities
- `src/listremo.pas`: Main `listremo` entry point (`cthreads` first).
- `src/listremo_thumb.pas`: Standalone `listremo-thumb` entry point.
- `src/core/`:
  - `lr_version.pas`: Application and schema version constants.
  - `lr_os.pas`: POSIX abstractions (free space, TTY, terminal width, PID, CPU).
  - `lr_config.pas`: DB and thumbnail path resolution (CLI/env/XDG).
  - `lr_model.pas`: Domain records (`TRoot`, `TEntry`, `TTargetSpec`, stats).
  - `lr_pattern.pas`: SQL `LIKE`/glob wildcards and per-root ignore matching.
  - `lr_args.pas`: CLI argument cursor (`TArgCursor`).
- `src/db/`:
  - `lr_sqlite.pas`: Exception-safe `sqlite3dyn` database/statement wrapper.
  - `lr_db_conn.pas`, `lr_db_migration.pas`, `lr_db_schema.pas`,
    `lr_db_sql.pas`: Connections, WAL pragmas, v0-v4 migrations, SQL builders.
  - `lr_db_repo.pas`: `TRootRepository` and `TEntryRepository`.
  - `lr_db_locks.pas`: Cooperative host/PID sync locks.
  - `lr_db_backup.pas`: Atomic `VACUUM INTO` backups.
- `src/sync/`:
  - `lr_sha256.pas`: OpenSSL `libcrypto` + pure-Pascal SHA-256.
  - `lr_hasher.pas`: Streaming file hashing and UTF-8 Merkle directory hashing.
  - `lr_progress.pas`, `lr_scanner.pas`: Incremental symlink-safe scanner.
- `src/output/`:
  - `lr_out_options.pas`, `lr_out_units.pas`, `lr_assets.pas`: Options,
    human/ISO formatting, and `data2inc`-embedded CSS/JS.
  - `lr_out_console.pas`, `lr_out_csv.pas`, `lr_out_html.pas`,
    `lr_out_thumbs.pas`, `lr_out_formatter.pas`: Console, CSV, HTML, and lazy
    `_img/` thumbnail export.
- `src/cli/`: Subcommand handlers (`root`, `ignore`, `sync`, `list`/`files`,
  `duplicates`, `unique`, `import`, `migrate`).
- `src/thumb/`: `listremo-thumb` model, header dimension parsers, sharded
  storage, `TProcess` `ffmpeg`/`ffprobe` encoder, `thumbs.db` repos, and CLI
  commands (`generate`, `delete`, `prune`, `status`, `export`, `migrate`).

## 3. Architectural Invariants
- `cthreads` must remain first in the `uses` clause of every program binary.
- Empty files and empty directories hash to `'0'`; directory Merkle hashes
  sort children in raw UTF-8 byte order (`CompareStr`).
- Live `entries` rows are updated atomically via `temp.sync_staged_entries`.
- Schema mismatch forces `PRAGMA query_only = ON`.

## 4. Development & Verification Commands
- Release build: `make`
- Debug build: `make debug`
- Unit tests (`fpcunit` + `heaptrc`): `make test`
- D cross-compatibility parity tests: `make parity-test`
