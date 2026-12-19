# listremo-fpc

Modern Free Pascal (`{$mode objfpc}{$H+}`) rewrite of `listremo` and
`listremo-thumb` with strict 100% CLI and SQLite database compatibility
(`listremo.db` schema v4 and `thumbs.db` schema v1).

## Prerequisites

- Free Pascal Compiler (`fpc` 3.2.2+ with `data2inc`)
- SQLite 3 shared library (`libsqlite3`)
- Optional (for hardware-accelerated SHA-256): OpenSSL `libcrypto` (falls back
  automatically to a built-in pure-Pascal FIPS 180-4 SHA-256 implementation)
- Optional (runtime for `listremo-thumb`): `ffmpeg` and `ffprobe`

## Building

```bash
# Build release binaries (./listremo and ./listremo-thumb)
make

# Build debug binaries with heaptrc and runtime range/overflow checks
make debug

# Build individual binaries
make listremo
make thumb
```

## Testing

```bash
# Run fpcunit suite (compiled with -gh heaptrc leak checking)
make test

# Run cross-compatibility parity tests against the D binaries
make parity-test
```

## Documentation

See [ARCHITECTURE.md](ARCHITECTURE.md) for the module map, invariants, and
build targets.
