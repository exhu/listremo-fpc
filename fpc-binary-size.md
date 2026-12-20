# Free Pascal Binary Size Analysis: `listremo` and `listremo-thumb`

**Toolchain:** Free Pascal Compiler (FPC) 3.2.2 (`x86_64-linux`), GNU `ld.bfd` / `ld.gold`  
**Build profile analyzed:** `make release` (`-Mobjfpc -Sh -Fcutf8 -O3 -CX -XXs`)  
**Target binaries:**
- `listremo`: **718,744 bytes** (701.9 KiB), stripped ELF64 executable, dynamically linked (`libc.so.6` only)
- `listremo-thumb`: **665,944 bytes** (650.3 KiB), stripped ELF64 executable, dynamically linked (`libc.so.6` only)

---

## 1. Executive Summary

Both binaries are already smartlinked (`-CX -XX`) and stripped (`-Xs`). Smartlinking alone cuts ~1.20 MiB (~63%) off the un-smartlinked release build (1.92 MB / 1.84 MB) and ~5.7 MB (~89%) off the debug build (6.40 MB / 5.88 MB).

Despite that, **only 23.6% of `listremo` (~167 KiB) and 15.9% of `listremo-thumb` (~104 KiB) is actual application code and data**. Roughly **76–84% of both executables** comes from FPC runtime/library infrastructure and generic template instantiations that survive `--gc-sections` because of **unit initialization (`initialization` / `class constructor`) anchors and Virtual Method Tables (VMTs)**.

### Top Contributors at a Glance

| Contributor | `listremo` (bytes) | `%` of mapped | `listremo-thumb` (bytes) | `%` of mapped | Why `--gc-sections` cannot drop it |
|---|---:|---:|---:|---:|---|
| **`Generics.Collections` ecosystem** (`rtl-generics` + `Variants`/`VarUtils` + app `TDictionary` specializations) | **233,864** | **33.0%** | **222,536** | **34.0%** | `Generics.Defaults` runs 10 `THashService` class constructors at init and imports `Variants` |
| **Application code & data** (excluding generic specializations) | **167,248** | **23.6%** | **104,032** | **15.9%** | Actual CLI, DB, scanner, output, and thumbnail logic |
| **`Classes` + `TypInfo` + `RTLConsts`** | **115,600** | **16.3%** | **116,272** | **17.7%** | `Classes` `CommonInit` registers `TComponent`, pinning `TReader`/`TWriter` streaming VMTs |
| **`SysUtils` + `SysConst` + `Errors`** | **88,696** | **12.5%** | **92,576** | **14.1%** | `SysUtils` init installs `TEncoding`, exception handlers, and `SysConst` strings |
| **`System` + `cthreads` + POSIX RTL** (`unix`, `baseunix`, `math`, etc.) | **83,768** | **11.8%** | **86,104** | **13.1%** | Core heap/string/dynarray/exception/thread runtime |
| **`fcl-process`** (`process`, `pipes`) | 0 | 0.0% | **16,032** | **2.4%** | `TProcess` wrapper for `ffmpeg`/`ffprobe` |
| **`sqlite3dyn`** | **15,408** | **2.2%** | **15,408** | **2.4%** | Hardcodes all 228 SQLite C symbol names (only 21 functions are called) |
| **`DateUtils` + CRT + alignment fills** | **3,833** | **0.5%** | **1,897** | **0.3%** | `DateUtils` smartlinks cleanly (~1.9 KiB); minimal CRT glue |
| **Total mapped non-BSS sections** | **708,417** | **100%** | **655,153** | **100%** | *(+ ~10.3–10.8 KiB ELF headers & 4 KiB segment padding = file size)* |

### Can They Be Smaller?

**Yes — substantially:**
- **Zero source changes (compiler & linker flags only):** **−8 to −29 KiB (−1.1% to −4.4%)**, bringing `listremo` to **690–711 KiB** and `listremo-thumb` to **636–658 KiB**.
- **High-ROI source refactorings (replacing `Generics.Collections` + `Classes` + `sqlite3dyn`):** **−350 to −380 KiB (−50% to −58%)**, bringing `listremo` to **~330–360 KiB** and `listremo-thumb` to **~275–305 KiB** with zero loss of functionality or runtime performance (and faster compile times).

---

## 2. ELF Section & Segment Layout

Measured with `size -A` and `readelf -S -l` on the release binaries produced by `Makefile`:

| ELF Section | `listremo` (bytes) | `%` of file | `listremo-thumb` (bytes) | `%` of file | Contents |
|---|---:|---:|---:|---:|---|
| `.text` | 508,880 | 70.8% | 471,344 | 70.8% | Executable machine code |
| `.data` | 130,912 | 18.2% | 123,168 | 18.5% | VMTs (~50%), RTTI/init tables (~19%), `Generics.Defaults` hash tables (~14%), assets |
| `.rodata` | 66,960 | 9.3% | 58,976 | 8.9% | String literals, SQL statements, `sqlite3dyn` symbol table, `SysConst`/`RTLConsts`/`Errors` |
| ELF headers + dynamic tables + `.init`/`.plt`/`.fini`/`.fpcdata`/`.comment`/`.shstrtab` + 4 KiB `LOAD` padding | 11,992 | 1.7% | 12,456 | 1.9% | 4 page-aligned `LOAD` segments (`R`, `R E`, `R`, `RW`) under GNU `ld.bfd` `-z separate-code` |
| **Total file size on disk** | **718,744** | **100.0%** | **665,944** | **100.0%** | |
| `.bss` *(NOBITS — 0 bytes on disk)* | 45,832 | — | 46,280 | — | Zero-initialized globals and static buffers |

### What Is Inside `.data` and `.rodata`?

A common assumption is that embedded web assets (`assets/report.css` + `assets/report.js`) or SQL text dominate data sections. Linker map analysis (`fpc -Xm`) shows the opposite — **embedded assets are only 4,688 bytes (0.7% of `listremo`)**, while **over 82% of `.data` is compiler/runtime metadata**:

| `.data` Component | `listremo` | `%` of `.data` | `listremo-thumb` | `%` of `.data` |
|---|---:|---:|---:|---:|
| VMTs (Virtual Method Tables) | 64,664 B | 49.4% | 61,504 B | 50.0% |
| RTTI & Managed-Type Init Tables | 24,352 B | 18.6% | 24,616 B | 20.0% |
| `Generics.Defaults` hash dispatch tables | 18,288 B | 14.0% | 18,288 B | 14.9% |
| Other initialized globals/tables | 10,560 B | 8.1% | 10,240 B | 8.3% |
| Embedded HTML assets (`ReportCssBytes`, `ReportJsBytes`) | 4,688 B | 3.6% | 0 B | 0.0% |
| `SysUtils` tables (`CodePageNames`, etc.) | 4,248 B | 3.2% | 4,248 B | 3.5% |
| `resourcestring` descriptors | 4,032 B | 3.1% | 4,192 B | 3.4% |

| `.rodata` Component | `listremo` | `%` of `.rodata` | `listremo-thumb` | `%` of `.rodata` |
|---|---:|---:|---:|---:|
| Application literals (SQL, CLI help, messages) | 29,672 B | 44.4% | 19,952 B | 33.9% |
| RTL error/resource strings (`SysConst`, `RTLConsts`, `Errors`) | 16,344 B | 24.4% | 16,344 B | 27.7% |
| Other RTL/FCL constants & strings | 11,152 B | 16.7% | 12,896 B | 21.9% |
| `sqlite3dyn` C symbol names (228 strings) | 9,728 B | 14.5% | 9,728 B | 16.5% |

*(Minor note: `lr_assets.pas` includes `data2inc`-generated typed constants under default `{$J+}` writable constants, placing `ReportCssBytes` and `ReportJsBytes` in writable `.data` rather than read-only `.rodata`.)*

---

## 3. Unit-by-Unit Size Breakdown

Parsed from GNU `ld` map files generated via `fpc -Xm` with identical release flags (`-O3 -CX -XX`).

### 3.1 Top Units in `listremo` (708,417 B mapped non-BSS)

| Rank | Category | Unit | Total (B) | `%` | `.text` | `.rodata` | `.data` |
|---:|---|---|---:|---:|---:|---:|---:|
| 1 | `fpc:rtl` | `classes.o` | 95,232 | 13.4% | 75,968 | 1,104 | 18,160 |
| 2 | `fpc:rtl` | `sysutils.o` | 73,600 | 10.4% | 49,808 | 5,184 | 18,608 |
| 3 | `fpc:rtl-generics` | `generics.defaults.o` | 71,704 | 10.1% | 44,256 | 0 | 27,448 |
| 4 | `fpc:rtl` | `system.o` | 70,432 | 9.9% | 64,832 | 648 | 4,952 |
| 5 | `app` *(67% generics)* | `lr_db_repo.o` | 63,864 | 9.0% | 39,312 | 5,296 | 19,256 |
| 6 | `fpc:rtl-objpas` | `variants.o` | 42,328 | 6.0% | 33,904 | 1,256 | 7,168 |
| 7 | `fpc:rtl-objpas` | `varutils.o` | 30,880 | 4.4% | 30,464 | 120 | 296 |
| 8 | `app` *(46% generics)* | `lr_out_html.o` | 28,224 | 4.0% | 19,360 | 3,160 | 5,704 |
| 9 | `app` *(72% generics)* | `lr_out_thumbs.o` | 18,824 | 2.7% | 12,496 | 280 | 6,048 |
| 10 | `app` *(79% generics)* | `lrt_db_repo.o` | 17,440 | 2.5% | 11,440 | 528 | 5,472 |
| 11 | `fpc:sqlite` | `sqlite3dyn.o` | 15,408 | 2.2% | 5,552 | 9,728 | 128 |
| 12 | `fpc:rtl` | `typinfo.o` | 14,224 | 2.0% | 12,768 | 328 | 1,128 |
| 13 | `app` | `lr_out_console.o` | 11,776 | 1.7% | 10,400 | 1,056 | 320 |
| 14 | `app` | `lr_cmd_sync.o` | 11,720 | 1.7% | 8,864 | 1,728 | 1,128 |
| 15 | `app` | `lr_scanner.o` | 11,288 | 1.6% | 9,968 | 640 | 680 |
| 16 | `fpc:rtl` | `sysconst.o` | 10,104 | 1.4% | 0 | 7,752 | 2,352 |
| 17 | `fpc:rtl` | `cthreads.o` | 7,304 | 1.0% | 5,664 | 1,608 | 32 |
| 18 | `app` | `listremo.o` | 7,112 | 1.0% | 5,024 | 1,560 | 480 |
| 19 | `app` | `lr_sqlite.o` | 6,608 | 0.9% | 4,960 | 760 | 888 |
| 20 | `fpc:rtl` | `rtlconsts.o` | 6,144 | 0.9% | 0 | 4,784 | 1,360 |

### 3.2 Top Units in `listremo-thumb` (655,153 B mapped non-BSS)

| Rank | Category | Unit | Total (B) | `%` | `.text` | `.rodata` | `.data` |
|---:|---|---|---:|---:|---:|---:|---:|
| 1 | `fpc:rtl` | `classes.o` | 95,904 | 14.6% | 76,592 | 1,104 | 18,208 |
| 2 | `fpc:rtl` | `sysutils.o` | 77,480 | 11.8% | 53,392 | 5,480 | 18,608 |
| 3 | `fpc:rtl` | `system.o` | 72,752 | 11.1% | 66,928 | 840 | 4,984 |
| 4 | `fpc:rtl-generics` | `generics.defaults.o` | 71,704 | 10.9% | 44,256 | 0 | 27,448 |
| 5 | `app` *(82% generics)* | `lrt_db_repo.o` | 52,912 | 8.1% | 31,664 | 2,200 | 19,048 |
| 6 | `fpc:rtl-objpas` | `variants.o` | 42,328 | 6.5% | 33,904 | 1,256 | 7,168 |
| 7 | `app` *(87% generics)* | `lrt_db_catalog.o` | 32,400 | 4.9% | 20,912 | 848 | 10,640 |
| 8 | `fpc:rtl-objpas` | `varutils.o` | 30,880 | 4.7% | 30,464 | 120 | 296 |
| 9 | `app` | `lrt_cmd_generate.o` | 15,696 | 2.4% | 12,864 | 1,648 | 1,184 |
| 10 | `fpc:sqlite` | `sqlite3dyn.o` | 15,408 | 2.4% | 5,552 | 9,728 | 128 |
| 11 | `fpc:rtl` | `typinfo.o` | 14,224 | 2.2% | 12,768 | 328 | 1,128 |
| 12 | `fpc:fcl-process` | `process.o` | 14,144 | 2.2% | 9,152 | 1,464 | 3,528 |
| 13 | `fpc:rtl` | `sysconst.o` | 10,104 | 1.5% | 0 | 7,752 | 2,352 |
| 14 | `app` | `lrt_encoder.o` | 10,032 | 1.5% | 7,840 | 2,008 | 184 |
| 15 | `app` | `lrt_model.o` | 7,744 | 1.2% | 4,784 | 1,632 | 1,328 |
| 16 | `fpc:rtl` | `cthreads.o` | 7,304 | 1.1% | 5,664 | 1,608 | 32 |
| 17 | `app` | `lr_sqlite.o` | 6,720 | 1.0% | 5,024 | 808 | 888 |
| 18 | `fpc:rtl` | `rtlconsts.o` | 6,144 | 0.9% | 0 | 4,784 | 1,360 |
| 19 | `fpc:rtl` | `errors.o` | 4,992 | 0.8% | 176 | 3,808 | 1,008 |
| 20 | `app` | `lr_db_repo.o` | 4,952 | 0.8% | 4,048 | 808 | 96 |

---

## 4. Deep-Dive: What Contributes Most and Why

### 4.1 `Generics.Collections` (`TDictionary`) — **~234 KiB (33%) / ~223 KiB (34%)**

This is the **single largest source of binary bloat** in both executables, even though `Generics.Collections` is only used for `TDictionary<K, V>` in 5 source files:
- `src/db/lr_db_repo.pas`: `TDictionary<string, TCachedFileEntry>`, `TDictionary<string, Int64>`
- `src/output/lr_out_html.pas`: `TDictionary<string, TTreeNode>`
- `src/output/lr_out_thumbs.pas`: `TDictionary<string, TThumbCacheEntry>`
- `src/thumb/lrt_db_repo.pas`: `TDictionary<string, Boolean>`, `TDictionary<string, TThumbExisting>`
- `src/thumb/lrt_db_catalog.pas`: `TDictionary<Int64, string>`, `TDictionary<string, SizeInt>` *(note: on `x86_64`, `SizeInt = Int64`, duplicating the same key/value shape as `lr_db_repo.pas`)*

Its cost comes from **three separate layers**:

1. **`Generics.Defaults` initialization anchor (77.2 KiB):**  
   Inspection of `generics.defaults.o` relocations reveals that `GENERICS.DEFAULTS_$$_init_implicit$` unconditionally invokes **10 generic hash-service class constructors** (`7 × THashService<...>.Create` and `3 × TExtendedHashService<...>.Create`, each 2,736 bytes of `.text` — 27.4 KiB of constructor code alone!) plus their static hash lookup tables (16.6 KiB in `.data`), VMTs (7.3 KiB), and `generics.hashes.o` (4.9 KiB). Even though the project only ever hashes `AnsiString` and `Int64`, every hash algorithm and `TTypeKind` service table is pinned live at startup.
2. **Transitive pull-in of `Variants` + `VarUtils` (73.2 KiB):**  
   Because `Generics.Defaults` supports default comparison/hashing for `Variant`, it uses `Variants`. `VARIANTS_$$_init$` calls `SetSysVariantManager` and registers property hooks in `TypInfo`, pinning the entire Variant arithmetic/conversion/SafeArray machinery (`variants.o` 42.3 KiB + `varutils.o` 30.9 KiB) even though `listremo` never uses `Variant`.
3. **Per-specialization monomorphization bloat inside app `.o` files (83.5 KiB / 72.3 KiB):**  
   Each `specialize TDictionary<K, V>` instantiates an entire class hierarchy (`TOpenAddressingLP`, `TCustomDictionary`, `TKeyCollection`, `TValueCollection`, `TEnumerator`, `TCustomDictionaryEnumerator`, `TPair`) with full VMTs and RTTI — **~13–22 KiB per specialization**:

| App Unit | Total Unit Size | Generic Specializations | `%` Generic | True App Code + Data |
|---|---:|---:|---:|---:|
| `lr_db_repo.o` (`listremo`) | 63,864 B | 43,016 B | 67.4% | 20,848 B |
| `lrt_db_repo.o` (`listremo`) | 17,440 B | 13,856 B | 79.4% | 3,584 B |
| `lr_out_thumbs.o` (`listremo`) | 18,824 B | 13,616 B | 72.3% | 5,208 B |
| `lr_out_html.o` (`listremo`) | 28,224 B | 12,968 B | 45.9% | 15,256 B |
| `lrt_db_repo.o` (`listremo-thumb`) | 52,912 B | 43,392 B | 82.0% | 9,520 B |
| `lrt_db_catalog.o` (`listremo-thumb`) | 32,400 B | 28,064 B | 86.6% | 4,336 B |

### 4.2 `Classes` + `TypInfo` + `RTLConsts` — **~116 KiB (16–18%)**

The single largest function in both executables is `classes.o`'s `TWriter.WriteProperty` (6,416 bytes), alongside `TReader` (14,816 B), `TWriter` (10,368 B), `TBinaryObjectReader` (4,256 B), `TBinaryObjectWriter` (3,696 B), `TComponent` (3,392 B), `TResourceStream` (1,184 B), and 16.8 KiB of VMT/RTTI tables — **the entire Delphi/Lazarus `.lfm`/`.dfm` component streaming subsystem**, despite both tools being headless CLI utilities.

**Why `--gc-sections` cannot strip it:**  
Merely listing `Classes` in any unit's `uses` clause invokes `CLASSES_$$_init$` → `CLASSES_$$_COMMONINIT`, which unconditionally calls:
```pascal
RegisterInitComponentHandler(TComponent, @DefaultInitHandler);
```
This pins `VMT_$CLASSES_$$_TCOMPONENT` as live. Because `TComponent`'s VMT references `ReadState(TReader)`, `WriteState(TWriter)`, and `DefineProperties(TFiler)`, and `DefaultInitHandler` calls `InitComponentRes` → `TResourceStream` → `TReader`, the linker is forced to retain the entire streaming graph and `TypInfo` RTTI layer.

**Controlled micro-benchmark confirmation** (empty `program` compiled with `-O3 -CX -XXs`):

| Minimal Program | Stripped Size | Delta vs `SysUtils` |
|---|---:|---:|
| Empty `program` (`System` only) | 34,864 B (34.0 KiB) | — |
| `+ cthreads` | 48,792 B (47.6 KiB) | — |
| `+ SysUtils` (`IntToStr`) | 99,824 B (97.5 KiB) | baseline |
| `+ SysUtils, DateUtils` | 100,288 B (97.9 KiB) | +0.5 KiB |
| `+ SysUtils, ghashmap` (`fcl-stl`) | 105,616 B (103.1 KiB) | **+5.7 KiB** |
| `+ SysUtils, fgl` (`TFPGMap`) | 106,240 B (103.8 KiB) | **+6.3 KiB** |
| `+ SysUtils, sqlite3dyn` | 117,768 B (115.0 KiB) | +17.5 KiB |
| `+ SysUtils, Variants` | 213,200 B (208.2 KiB) | +110.7 KiB |
| `+ SysUtils, Classes` *(unused!)* | **241,088 B (235.4 KiB)** | **+137.9 KiB** |
| `+ SysUtils, Contnrs` (`TFPHashList`, uses `Classes`) | 241,424 B (235.8 KiB) | +138.3 KiB |
| `+ SysUtils, Process` (`TProcess`, uses `Classes`) | 259,856 B (253.8 KiB) | +156.3 KiB |
| `+ SysUtils, Generics.Collections` (1 `TDictionary`) | **432,688 B (422.5 KiB)** | **+325.0 KiB** |
| `+ SysUtils, Generics.Collections` (2 `TDictionary`s) | 445,904 B (435.5 KiB) | +338.0 KiB |

**Actual `Classes` usage across `src/` is minimal:**
- `src/core/lr_os.pas`: imports `Classes` **solely** for `TThread.ProcessorCount` (which wraps `System.GetCPUCount`, available with zero extra imports).
- `src/thumb/lrt_db_catalog.pas`: imports `Classes` in `implementation` with **no symbols used**.
- `src/cli/lr_cmd_ignore.pas`, `src/core/lr_pattern.pas`, `src/sync/lr_scanner.pas`, `src/output/lr_out_html.pas`, `src/thumb/lrt_cmd_generate.pas`: only use `TStringList` (and `TList` in `lr_out_html.pas`), replaceable with `TStringArray` + a ~25-line quicksort/mergesort helper.
- `src/sync/lr_hasher.pas`, `src/output/lr_out_thumbs.pas`, `src/thumb/lrt_storage.pas`, `src/thumb/lrt_cmd_export.pas`, `src/thumb/lrt_encoder.pas`: only use `TFileStream` / `TMemoryStream`, replaceable with `SysUtils.FileOpen`/`FileCreate`/`FileRead`/`FileWrite`/`FileClose` or `BaseUnix.fpOpen`/`fpRead`/`fpWrite`/`fpClose`.
- `src/cli/lr_cmd_sync.pas`, `src/thumb/lrt_cmd_generate.pas`: only use `TThread` for worker threads, replaceable with `System.BeginThread` + `WaitForThreadTerminate` (already linked via `cthreads`).
- `src/thumb/lrt_encoder.pas`: uses `Process.TProcess` (which descends from `Classes.TComponent`), replaceable on Unix with ~40 lines of `BaseUnix.fpPipe` + `fpFork` + `fpExecvp` + `fpWaitPid`.

### 4.3 `SysUtils` + `SysConst` + `Errors` — **~89–93 KiB (12.5–14.1%)**

- `sysutils.o` (73.6–77.5 KiB): `SYSUTILS_$$_init$` installs `TEncoding` (`TMBCSSEncoding`, `TUnicodeEncoding`, `TBigEndianUnicodeEncoding`, `CodePageNames` table), exception hooks (`RunErrorToExcept` + standard `Exception` VMT hierarchy), and international/case tables. Additionally, calls to `Format(...)` pull in `Format` (3.5 KiB) and `FloatToStrFIntl` (6.3 KiB), and date formatting pulls in `DateTimeToString` (3.2 KiB).
- `sysconst.o` (10.1 KiB) and `errors.o` (5.0 KiB): English error string tables referenced by `RunErrorToExcept` / `SysErrorMessage`.
- **Verdict:** High utility per kilobyte for a 12.5 kLOC CLI codebase; generally worth keeping unless aiming for an ultra-minimal (<250 KiB) binary.

### 4.4 `sqlite3dyn` — **15.4 KiB (2.2–2.4%)**

`src/db/lr_sqlite.pas` calls only **21 SQLite C API functions** (`sqlite3_open_v2`, `sqlite3_close`, `sqlite3_exec`, `sqlite3_prepare_v2`, `sqlite3_step`, `sqlite3_reset`, `sqlite3_clear_bindings`, `sqlite3_finalize`, `sqlite3_bind_{int64,null,text,blob}`, `sqlite3_column_{type,int64,text,blob,bytes}`, `sqlite3_changes`, `sqlite3_last_insert_rowid`, `sqlite3_errmsg`, `sqlite3_free`).

FPC's stock `sqlite3dyn` unit resolves **228 SQLite symbols** in a single `LoadAddresses` function (4,832 B `.text`) referencing 228 C-string names (9,728 B `.rodata`). Because all 228 lookups live inside one function, `--gc-sections` cannot discard the 207 unused ones.

### 4.5 Language & Codegen Factors in FPC 3.2.2

- **Implicit `setjmp` exception frames (`fpc_pushexceptaddr`):** On `x86_64-linux`, FPC 3.2.2 uses `setjmp`-based exception handling rather than zero-cost DWARF tables. Every routine declaring managed locals (`AnsiString`, dynamic arrays, interfaces) or explicit `try..finally` emits frame setup/teardown boilerplate. Across `build/units/*.o`, **919 of 2,413 functions (38.1%)** emit `fpc_pushexceptaddr` calls. Passing `AnsiString` and dynamic-array parameters as `const` (which this codebase mostly does well) prevents unnecessary ref-count copies and implicit frames in leaf helpers.
- **I/O checking (`{$I+}` / `-Ci`):** Enabled by default; inserts `fpc_iocheck` after every `Write`/`WriteLn` call, costing ~2.3 KiB in `listremo` and ~1.0 KiB in `listremo-thumb`.
- **System RTL precompilation:** The distro's `/usr/lib/fpc/3.2.2/units/x86_64-linux/` `.o` files **are** compiled with `-CX` (e.g., `system.o` has 1,283 `.text.*` sections, `classes.o` has 1,112), which is why `--gc-sections` works effectively on leaf RTL functions. However, because the RTL is precompiled, app-level flags like `-Os`, `-Oa`, and FPC WPO only apply to application units (and generic specializations instantiated within them), not to precompiled RTL `.o` files.

---

## 5. Compiler & Linker Optimization Benchmarks

All configurations were compiled from clean unit directories (`-FU`) on this machine and verified runnable (`--version`).

### 5.1 Measured Results

| Configuration | `listremo` File (B) | Delta vs Release | `listremo` `.text` (B) | `listremo-thumb` File (B) | Delta vs Release | `listremo-thumb` `.text` (B) |
|---|---:|---:|---:|---:|---:|---:|
| `make debug` (`-g -gl -gh -Criot -Sa`) | 6,403,864 | +5,685,120 | — | 5,876,384 | +5,210,440 | — |
| No smartlinking (`-O3 -Xs`) | 1,922,616 | +1,203,872 | 1,204,448 | 1,839,304 | +1,173,360 | 1,151,328 |
| `-Os -CX -XXs` *(pitfall: `-O0` + `-Os`!)* | 731,032 | +12,288 | 521,472 | 674,136 | +8,192 | 479,600 |
| `-O1 -CX -XXs` | 722,840 | +4,096 | 515,136 | 670,040 | +4,096 | 475,024 |
| **Current `Makefile` (`-O3 -CX -XXs`)** | **718,744** | **0** | **508,880** | **665,944** | **0** | **471,344** |
| `-O2 -CX -XXs` | 718,744 | 0 | 508,848 | 665,944 | 0 | 471,280 |
| `-O4 -CX -XXs` | 718,744 | 0 | 508,896 | 665,944 | 0 | — |
| `-O3 -Ci- -CX -XXs` | 714,648 | −4,096 | 506,560 | 661,848 | −4,096 | 470,352 |
| `-O3 -Os -CX -XXs` *(or `-O2 -Os`)* | 714,776 | −3,968 | 507,296 | 661,912 | −4,032 | 470,176 |
| `-O3 -Os -CX -XXs -k-z -knoseparate-code` | 710,680 | −8,064 | 507,296 | 657,816 | −8,128 | 470,176 |
| `ld.gold` (`-O3 -Os`, `--icf=safe`) | 706,664 | −12,080 | 501,616 | 653,800 | −12,144 | 465,664 |
| Two-pass WPO (`-O3 -Os -OWall`/`-Owall`) | 702,248 | −16,496 | 494,896 | 652,792 | −13,152 | 459,072 |
| Two-pass WPO + `-k-z -knoseparate-code` | 698,152 | −20,592 | 494,896 | 644,600 | −21,344 | 459,072 |
| `ld.gold` (`-O3 -Os`, `--icf=all`) | 690,280 | −28,464 | 487,248 | 641,512 | −24,432 | 454,032 |
| **WPO + `-O3 -Os` + `ld.gold --icf=all`** | **690,040** | **−28,704 (−4.0%)** | **485,360** | **636,488** | **−29,456 (−4.4%)** | **450,848** |

### 5.2 Key Compiler & Linker Takeaways

1. **Always combine `-Os` with `-O2` or `-O3` (`-O3 -Os`):**  
   In FPC, `-Os` does **not** imply `-O2`/`-O3` (unlike GCC/Clang). Passing `-Os` alone disables level-2/3 optimizations and **increases** binary size by +8–12 KiB. Combining `-O3 -Os` (or `-O2 -Os`) enables register allocation, peephole, CSE, and stackframe omission while tuning codegen and alignment for size (making extra `-Oaproc=1 -Oaloop=1 -Oajump=1` flags redundant).
2. **`-k-z -knoseparate-code` saves 4 KiB cleanly with `ld.bfd`:**  
   Modern GNU `ld.bfd` defaults to `-z separate-code`, placing `.init`/`.text`/`.fini` on its own 4 KiB-padded `LOAD` segment. Passing `-k-z -knoseparate-code` merges read-only/executable headers and eliminates one 4 KiB padding gap (note: slightly reduces W^X page separation for read-only headers).
3. **FPC Whole-Program Optimization (`-FW`/`-Fw` + `-OWall`/`-Owall`) saves 13–16 KiB on app units:**  
   Two-pass WPO enables `DEVIRTCALLS`, `OPTVMTS`, and `SYMBOLLIVENESS`:
   ```bash
   # Pass 1 (must keep symbols via -Xs- for SYMBOLLIVENESS)
   fpc ... -O3 -Os -CX -XX -Xs- -OWall -FWbuild/listremo.wpo -olistremo src/listremo.pas
   # Pass 2 (apply WPO and strip)
   fpc ... -O3 -Os -CX -XXs -Owall -Fwbuild/listremo.wpo -olistremo src/listremo.pas
   ```
   Because precompiled RTL units are not recompiled in Pass 2, WPO currently prunes unused virtual methods only from application classes and `TDictionary` specializations. Recompiling the RTL itself with WPO would additionally let `OPTVMTS`/`SYMBOLLIVENESS` prune unreachable `Classes` streaming virtuals, though that requires a custom RTL build.
4. **Identical Code Folding (`ld.gold --icf=all` or `lld --icf=all`) saves 20–29 KiB:**  
   Because `Generics.Defaults` emits 10 nearly identical 2,736-byte `THashService.Create` constructors and `TDictionary` specializations duplicate identical helper code, `--icf=all` folds ~16–20 KiB of duplicate `.text` (caveat: `--icf=all` merges functions with identical machine code even if their addresses are taken; `--icf=safe` is guaranteed address-safe and saves ~12 KiB). Note that FPC's generated `link.res` uses a GNU `ld.bfd` `INSERT AFTER .data;` script snippet that `ld.gold` rejects without minor script adjustment.
5. **Check `-Xs` vs `-g` and `~/.fpc.cfg`:**  
   FPC ignores `-Xs` whenever `-g` is active (explaining why debug builds stay ~6 MB even if `-Xs` is passed). Also note `/home/yur/.fpc.cfg` already enables `-Xs` when `DEBUG` is not defined and passes `-k-rpath=/home/yur/.local/lib` (which embeds a `RUNPATH` entry in release binaries; portable distribution builds should pass `-n` or override with an explicit config).
6. **Flags with negligible or negative effect here:**
   - `-Si-` (disable inlining), `-OoNOLOOPUNROLL`, `-CpCOREAVX2 -OpCOREAVX2`, and `-O4` changed `.text` by <100 bytes on this workload.
   - `-Ci-` saves ~1–2.3 KiB of `fpc_iocheck` calls, but disables automatic runtime error reporting on broken stdout/file `WriteLn` I/O — only use selectively (`{$I-}` around non-critical blocks) if desired.

---

## 6. Prioritized Recommendations & Projected Sizes

### Roadmap by Effort vs. Impact

| Tier | Action | Est. Savings (`listremo`) | Est. Savings (`listremo-thumb`) | Projected Sizes | Complexity / Trade-offs |
|---|---|---:|---:|---|---|
| **Tier 1** | **Makefile flags:** `-O3 -Os -CX -XXs -k-z -knoseparate-code` (+ optional 2-pass WPO) | −8 to −21 KiB (−1–3%) | −8 to −21 KiB (−1–3%) | **~698–711 KiB** / **~645–658 KiB** | Trivial; zero source edits. |
| **Tier 2** | **Replace `Generics.Collections.TDictionary` (5 files)** with a small custom open-addressing hash map (or `fcl-stl` `ghashmap` / `fgl` `TFPGMap`) | **−215 to −230 KiB** *(−31%)* | **−205 to −220 KiB** *(−32%)* | **~485–505 KiB** / **~445–460 KiB** | **Highest ROI.** ~150 lines of reusable map code; eliminates `generics.defaults`, `variants`, `varutils`, and per-type `TDictionary` bloat; speeds up compilation. |
| **Tier 3** | **Eliminate `Classes` dependency:**<br>• `lr_os.pas`: `System.GetCPUCount` instead of `TThread.ProcessorCount`<br>• `lrt_db_catalog.pas`: remove unused `Classes`<br>• Replace `TStringList`/`TList` with `TStringArray` + sort helper<br>• Replace `TFileStream`/`TMemoryStream` with `SysUtils.File*` / `BaseUnix.fp*`<br>• Replace `TThread` with `System.BeginThread`<br>• `lrt_encoder.pas`: replace `TProcess` with `fpPipe`/`fpFork`/`fpExecvp` | **−110 to −115 KiB** *(−16%)* | **−125 to −132 KiB** *(−20%)* | **~365–390 KiB** / **~310–335 KiB** | Moderate refactor (~250–350 LOC across ~12 files). Removes `classes.o`, `typinfo.o`, `rtlconsts.o`, and (in `listremo-thumb`) `process.o`/`pipes.o`. |
| **Tier 4** | **Replace `sqlite3dyn` with a minimal 21-symbol dynamic loader** in `lr_sqlite.pas` (using `dynlibs`, or direct `external 'libsqlite3.so.0'`) + Tier 1 flags (`-O3 -Os`, WPO, `-knoseparate-code`) | **−14 KiB** *(+ Tier 1)* | **−14 KiB** *(+ Tier 1)* | **~330–360 KiB** / **~275–305 KiB** | Low effort (~60 lines in `src/db/lr_sqlite.pas`). Keeps exact same dynamic-load fallback behavior as today while dropping 207 unused SQLite symbols. |
| **Tier 5 (Optional)** | **Executable packing (UPX)** (`upx --best` / `--lzma`) | −60–70% on disk | −60–70% on disk | **~210–250 KiB** *(or ~110–130 KiB post-Tier 4)* | Zero code changes, but adds ~5–15 ms startup decompression, prevents shared clean pages across instances (higher RSS), and can trigger AV heuristics. |

### Not Recommended
- **Removing `SysUtils`:** Would reclaim another ~80–90 KiB (pushing binaries toward ~200–250 KiB), but sacrifices `Exception` handling, string/path utilities, and `Format` across all 52 source files — poor maintainability trade-off for this codebase.
- **Disabling implicit exceptions (`{$IMPLICITEXCEPTIONS OFF}`):** Would shrink `.text` by eliminating `fpc_pushexceptaddr` frames, but **causes memory leaks on any raised exception** when `AnsiString` or dynamic arrays are in scope. Only safe on leaf functions with no managed locals or exception paths (where FPC already omits the frame automatically).
- **Minifying `assets/report.css` / `assets/report.js`:** Total asset footprint is only 4,688 bytes (0.7% of `listremo`), so minification yields at most ~1–1.5 KiB.

---

## 7. Quick-Win Checklist

1. **Immediate (5 minutes):**
   - Change `RELEASE_FLAGS` in `Makefile` from `-O3 -CX -XXs` to `-O3 -Os -CX -XXs -k-z -knoseparate-code` (−8 KiB immediately).
   - Add `{$J-}` to `src/output/lr_assets.pas` so embedded CSS/JS live in `.rodata` instead of writable `.data`.
   - Remove unused `Classes` from `src/thumb/lrt_db_catalog.pas` and replace `TThread.ProcessorCount` with `System.GetCPUCount` in `src/core/lr_os.pas` (prepares for Tier 3).
2. **Biggest single win (Tier 2, ~−220 KiB / −33%):**
   - Introduce a small, zero-dependency `lr_hashmap.pas` (open-addressing hash table using FNV-1a/Wyhash over `string` and `Int64` keys, or `fcl-stl` `ghashmap`) and remove `Generics.Collections` from `lr_db_repo.pas`, `lr_out_html.pas`, `lr_out_thumbs.pas`, `lrt_db_repo.pas`, and `lrt_db_catalog.pas`.
3. **Second biggest win (Tier 3 + Tier 4, another ~−130–145 KiB):**
   - Remove the remaining `Classes` and `Process` usages (`TStringList`, `TFileStream`, `TThread`, `TProcess`) and replace `sqlite3dyn` with a 21-function `dynlibs` loader inside `src/db/lr_sqlite.pas`.
   - Result: **`listremo` ~330–360 KiB** and **`listremo-thumb` ~275–305 KiB** — cutting both binaries roughly in **half** while keeping clean, idiomatic Free Pascal.

---

## 8. References

- **FPC User's Guide — Smartlinking (`-CX`, `-XX`) & Stripping (`-Xs`):** https://www.freepascal.org/docs-html/user/usersu26.html and https://www.freepascal.org/docs-html/prog/progse30.html
- **FPC Programmer's Guide — Optimization switches (`-O1`..`-O4`, `-Os`, `-Oa`, `-Oo`):** https://www.freepascal.org/docs-html/prog/progsu58.html
- **FPC Wiki — Whole-Program Optimization (`-FW`, `-Fw`, `-OW`, `-Ow`):** https://wiki.freepascal.org/Whole_Program_Optimization
- **FPC Wiki — Size Matters (why `Classes`, `SysUtils`, RTTI, and smartlinking affect executable size):** https://wiki.freepascal.org/Size_Matters
- **FPC Wiki — `Generics.Collections` & `fcl-stl`:** https://wiki.freepascal.org/Generics and https://wiki.freepascal.org/FCL-STL
- **GNU `ld` Manual — `--gc-sections`, `-z noseparate-code`, and `gold` `--icf`:** https://sourceware.org/binutils/docs/ld/Options.html
