#!/usr/bin/env bash
#
# mayhem/build.sh — build untrunc twice with upstream's own Makefile (FF_VER=shared, system FFmpeg):
#   1) /mayhem/untrunc-fuzz : the fuzz target, every project TU compiled with $SANITIZER_FLAGS
#      (ASan+UBSan, halting) + $DEBUG_FLAGS (DWARF 3), objects in .build_fuzz_shared/ (gitignored by
#      upstream's `.build_*`). It is a file-input CLI target: Mayhem instruments the ELF itself.
#   2) /mayhem/untrunc      : the oracle build with the project's normal flags (objects in
#      .build_shared/), run by mayhem/test.sh.
# The Makefile appends to CXXFLAGS/LDFLAGS with `+=`, so flags are passed through the ENVIRONMENT
# (a command-line CXXFLAGS= would replace upstream's -std=c++17 etc.). Both builds are incremental,
# so a re-run on a built tree is a no-op; nothing is fetched.
set -euo pipefail

[ -n "${SOURCE_DATE_EPOCH:-}" ] || unset SOURCE_DATE_EPOCH

: "${SANITIZER_FLAGS=-fsanitize=address,undefined -fno-sanitize-recover=all -fno-omit-frame-pointer}"
: "${DEBUG_FLAGS:=-g -gdwarf-3}"
: "${CC:=clang}" ; : "${CXX:=clang++}" ; : "${LIB_FUZZING_ENGINE:=-fsanitize=fuzzer}"
: "${MAYHEM_JOBS:=$(nproc)}"
: "${COVERAGE_FLAGS=}"
export SANITIZER_FLAGS DEBUG_FLAGS CC CXX LIB_FUZZING_ENGINE MAYHEM_JOBS COVERAGE_FLAGS

cd "$SRC"
# VER in the Makefile runs `git describe`; the tree may be owned by another uid at the PATCH tier.
export GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=safe.directory GIT_CONFIG_VALUE_0="$SRC"

# 1) sanitized fuzz target.
# Three UBSan checks are relaxed (only these; ASan and the rest of UBSan stay on and halting), each
# because it fires on EVERY valid MP4 before any parsing, so a halting check would make the target
# abort on every input:
#   null, nonnull-attribute  FileRead::read()/readBuffer() (src/file.cpp) take `&*v.begin()` and
#                            `memcpy(NULL, .., 0)` of an empty vector on zero-length reads. ASan still
#                            reports real null dereferences (SEGV).
#   alignment                untrunc reads big-endian ints straight out of byte buffers through
#                            `*(uint*)p` (e.g. src/mp4.cpp, src/codec.cpp); harmless on x86, and
#                            ASan still bounds-checks each of those loads.
FUZZ_SAN="$SANITIZER_FLAGS"
[ -z "$FUZZ_SAN" ] || FUZZ_SAN="$FUZZ_SAN -fno-sanitize=null,nonnull-attribute,alignment"
mkdir -p .build_fuzz_shared
$CXX $FUZZ_SAN $DEBUG_FLAGS -c mayhem/lsan_off.cc -o .build_fuzz_shared/lsan_off.o
env CXXFLAGS="-O1 $FUZZ_SAN $DEBUG_FLAGS" \
    LDFLAGS="$FUZZ_SAN $DEBUG_FLAGS $SRC/.build_fuzz_shared/lsan_off.o" \
  make -j"$MAYHEM_JOBS" CXX="$CXX" _DIR=.build_fuzz EXE=untrunc-fuzz untrunc-fuzz

# 2) oracle build, normal (upstream default) flags
env CXXFLAGS="$COVERAGE_FLAGS" LDFLAGS="$COVERAGE_FLAGS" \
  make -j"$MAYHEM_JOBS" CXX="$CXX" untrunc

ls -la "$SRC/untrunc-fuzz" "$SRC/untrunc"
