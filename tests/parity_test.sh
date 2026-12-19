#!/usr/bin/env bash
set -euo pipefail

FPC_DIR="$(cd "$(dirname "$0")/.." && pwd)"
D_DIR="$(cd "$FPC_DIR/.." && pwd)"

FPC_BIN="$FPC_DIR/listremo"
FPC_THUMB="$FPC_DIR/listremo-thumb"
D_BIN="$D_DIR/listremo"
D_THUMB="$D_DIR/listremo-thumb"

for b in "$FPC_BIN" "$FPC_THUMB" "$D_BIN" "$D_THUMB"; do
  if [[ ! -x "$b" ]]; then
    echo "Missing binary: $b" >&2
    exit 1
  fi
done

TMP="$(mktemp -d /tmp/listremo_parity_XXXXXX)"
trap 'rm -rf "$TMP"' EXIT

echo "=== 1. Creating fixture storage trees ==="
mkdir -p "$TMP/r1/empty_dir" "$TMP/r1/sub/deep" "$TMP/r1/dup_tree"
mkdir -p "$TMP/r2/dup_tree" "$TMP/r2/unique_dir"

printf "hello world\n" > "$TMP/r1/hello.txt"
printf "hello world\n" > "$TMP/r2/hello_copy.txt"
: > "$TMP/r1/empty.txt"
printf "nested data 123" > "$TMP/r1/sub/deep/file.bin"
printf "same content" > "$TMP/r1/dup_tree/a.txt"
printf "same content" > "$TMP/r2/dup_tree/a.txt"
printf "unique content" > "$TMP/r2/unique_dir/only.txt"
printf "ignored backup" > "$TMP/r1/temp.bak~"
printf "*~\n" > "$TMP/ignore.txt"

# Generate a tiny valid PNG using ffmpeg for thumbnail parity testing
ffmpeg -y -v error -f lavfi -i color=c=blue:s=320x240:d=1 -frames:v 1 "$TMP/r1/sample.png"

D_DB="$TMP/d.db"
FPC_DB="$TMP/fpc.db"

echo "=== 2. Adding roots, ignore patterns, and syncing with D vs FPC ==="
"$D_BIN" --db "$D_DB" root add r1 "$TMP/r1" >/dev/null
"$D_BIN" --db "$D_DB" root add r2 "$TMP/r2" >/dev/null
"$D_BIN" --db "$D_DB" ignore r1 "$TMP/ignore.txt" >/dev/null
"$D_BIN" --db "$D_DB" sync --all --no-backup --no-progress -j 2 >/dev/null

"$FPC_BIN" --db "$FPC_DB" root add r1 "$TMP/r1" >/dev/null
"$FPC_BIN" --db "$FPC_DB" root add r2 "$TMP/r2" >/dev/null
"$FPC_BIN" --db "$FPC_DB" ignore r1 "$TMP/ignore.txt" >/dev/null
"$FPC_BIN" --db "$FPC_DB" sync --all --no-backup --no-progress -j 2 >/dev/null

echo "=== 3. Comparing SQLite entries (file SHA-256 & directory Merkle hashes) ==="
QUERY="SELECT r.name, e.rel_path, e.parent_path, e.name, e.is_dir, e.size, e.sha256
       FROM entries e JOIN roots r ON r.id = e.root_id
       ORDER BY r.name, e.rel_path;"
sqlite3 "$D_DB" "$QUERY" > "$TMP/d_entries.txt"
sqlite3 "$FPC_DB" "$QUERY" > "$TMP/fpc_entries.txt"
diff -u "$TMP/d_entries.txt" "$TMP/fpc_entries.txt"
echo "  [OK] 100% identical file SHA-256 and directory Merkle hashes!"

echo "=== 4. Cross-opening DBs: CSV parity for list, duplicates, unique ==="
"$D_BIN" --db "$FPC_DB" --csv list r1 > "$TMP/d_list_fpc.csv"
"$FPC_BIN" --db "$D_DB" --csv list r1 > "$TMP/fpc_list_d.csv"
diff -u "$TMP/d_list_fpc.csv" "$TMP/fpc_list_d.csv"

"$D_BIN" --db "$FPC_DB" --csv duplicates --type all --skip-empty > "$TMP/d_dups.csv"
"$FPC_BIN" --db "$D_DB" --csv duplicates --type all --skip-empty > "$TMP/fpc_dups.csv"
diff -u "$TMP/d_dups.csv" "$TMP/fpc_dups.csv"

"$D_BIN" --db "$FPC_DB" --csv unique --type all --skip-empty > "$TMP/d_uniq.csv"
"$FPC_BIN" --db "$D_DB" --csv unique --type all --skip-empty > "$TMP/fpc_uniq.csv"
diff -u "$TMP/d_uniq.csv" "$TMP/fpc_uniq.csv"
echo "  [OK] Cross-DB CSV output is byte-for-byte identical!"

echo "=== 5. Testing import command ==="
IMP_DB="$TMP/imported.db"
"$FPC_BIN" --db "$IMP_DB" import "$D_DB" --no-backup >/dev/null
sqlite3 "$IMP_DB" "$QUERY" > "$TMP/imp_entries.txt"
diff -u "$TMP/d_entries.txt" "$TMP/imp_entries.txt"
echo "  [OK] Imported D catalog into FPC catalog cleanly!"

echo "=== 6. Testing listremo-thumb & HTML report thumbnail export ==="
THUMBS_DB="$TMP/thumbs.db"
THUMBS_DIR="$TMP/thumbs_data"
"$FPC_THUMB" --db "$D_DB" --thumbs-db "$THUMBS_DB" --data-dir "$THUMBS_DIR" \
  generate --all --sizes 128,256 --format webp -j 0 --no-progress >/dev/null

# Verify D listremo-thumb can read FPC-generated thumbs.db!
"$D_THUMB" --db "$D_DB" --thumbs-db "$THUMBS_DB" --data-dir "$THUMBS_DIR" status > "$TMP/d_thumb_status.txt"
grep -q "2" "$TMP/d_thumb_status.txt"

# Generate HTML report with thumbnails from FPC listremo
"$FPC_BIN" --db "$D_DB" --html -o "$TMP/report.html" \
  --thumbs-db "$THUMBS_DB" --thumbs-data-dir "$THUMBS_DIR" \
  list r1 >/dev/null
test -f "$TMP/report.html"
test -d "$TMP/report_img"
grep -q "report_img/" "$TMP/report.html"

# Also verify D listremo can generate HTML report from FPC thumbs.db
"$D_BIN" --db "$FPC_DB" --html -o "$TMP/report_d.html" \
  --thumbs-db "$THUMBS_DB" --thumbs-data-dir "$THUMBS_DIR" \
  list r1 >/dev/null
test -f "$TMP/report_d.html"
test -d "$TMP/report_d_img"

# Test delete & prune on thumbs.db
"$FPC_THUMB" --db "$D_DB" --thumbs-db "$THUMBS_DB" --data-dir "$THUMBS_DIR" \
  delete --sizes 128 --no-backup >/dev/null
"$FPC_THUMB" --db "$D_DB" --thumbs-db "$THUMBS_DB" --data-dir "$THUMBS_DIR" \
  prune --dry-run >/dev/null
echo "  [OK] listremo-thumb & HTML report cross-compatibility verified!"

echo "ALL PARITY CHECKS PASSED!"
