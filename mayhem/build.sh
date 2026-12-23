#!/usr/bin/env bash
#
# mayhem/build.sh — build this repo's fuzz harness(es). EDIT per repo.
#
# Runs inside the commit image (mayhem/Dockerfile) as `mayhem` in /mayhem. The base image
# (ghcr.io/savantenvs/base) already exports the build contract — use these, don't redefine:
#   CC, CXX             stock clang / clang++
#   LIB_FUZZING_ENGINE  -fsanitize=fuzzer   (link into each harness that has a LLVMFuzzer entry)
#   SANITIZER_FLAGS     -fsanitize=address,undefined -fno-sanitize-recover=all -fno-omit-frame-pointer
#                       (ASan + UBSan, both set to HALT — so Mayhem catches memory AND UB defects)
#   DEBUG_FLAGS         -g -gdwarf-3   (DWARF debug info — always on for fuzz/standalone builds,
#                       independent of the sanitizer off-switch; DWARF version must be < 4)
#   RUST_DEBUG_FLAGS    -C debuginfo=2 -C force-frame-pointers=yes -C llvm-args=-gdwarf-3
#                       (thread through RUSTFLAGS on every cargo-fuzz build)
#   GO_DEBUG_FLAGS      -gcflags=all=-N -l
#                       (thread through go build / go-fuzz-build so the linked ELF keeps symbols)
#   SRC                 /mayhem (the repo source)
#
# Contract: build EVERYTHING here — one runnable binary per fuzz harness, AND the project's test
# suite (so mayhem/test.sh only has to RUN it, never compile). Keep it ADDITIVE (build upstream as
# upstream documents; don't edit upstream files). IMPORTANT: build the PROJECT ITSELF with
# $SANITIZER_FLAGS and $DEBUG_FLAGS (not just the harness) so the fuzzed code is instrumented
# AND carries DWARF < 4 symbols — otherwise ASan/UBSan only see the harness, not the library
# you're trying to find bugs in, and backtraces won't resolve project source lines. Build the TEST
# suite with the project's NORMAL flags (a clean, independent build) so test.sh stays an honest
# functional oracle and won't false-fail on benign UB. Leave the test binary/runner where test.sh
# expects it.
set -euo pipefail

# clang rejects SOURCE_DATE_EPOCH='' (empty) — it must be unset or a valid integer.
[ -n "${SOURCE_DATE_EPOCH:-}" ] || unset SOURCE_DATE_EPOCH

# Build knobs come from the ENVIRONMENT (overridable), with sane defaults — no if-statements,
# just parameter-expansion fallbacks. Default sanitizers are the base's ASan+UBSan (halting); override
# per build via the Dockerfile's `--build-arg SANITIZER_FLAGS="..."`.
# NB: SANITIZER_FLAGS uses `=` (no colon) on purpose — `=` only fills when the var is UNSET, so an
# explicit EMPTY value (`--build-arg SANITIZER_FLAGS=`) is honored and builds with NO sanitizers
# (useful when you want the program's natural crash / full backtrace, not an ASan report). The other
# knobs use `:=` (default on empty too). MAYHEM_JOBS sets build parallelism (falls back to nproc).
: "${SANITIZER_FLAGS=-fsanitize=address,undefined -fno-sanitize-recover=all -fno-omit-frame-pointer}"
# DEBUG_FLAGS carries DWARF debug info INDEPENDENTLY of the sanitizer off-switch (so an empty
# SANITIZER_FLAGS still yields DWARF symbols). DWARF MUST be < 4 (Mayhem triage can't read >=4); clang-19's
# plain `-g` emits DWARF-5, so `-gdwarf-3` is explicit. Apply $DEBUG_FLAGS to the fuzz/harness/standalone
# builds (NOT the test/oracle build). Rust/Go carry the same intent via their language flags below.
: "${DEBUG_FLAGS:=-g -gdwarf-3}"
: "${RUST_DEBUG_FLAGS:=-C debuginfo=2 -C force-frame-pointers=yes -C llvm-args=-gdwarf-3}"
: "${GO_DEBUG_FLAGS:=-gcflags=all=-N -l}"
: "${CC:=clang}" ; : "${CXX:=clang++}" ; : "${LIB_FUZZING_ENGINE:=-fsanitize=fuzzer}"
: "${MAYHEM_JOBS:=$(nproc)}"
# COVERAGE_FLAGS: empty by default → no effect on the normal oracle build. Set it via the Dockerfile's
# `--build-arg COVERAGE_FLAGS="-fprofile-instr-generate -fcoverage-mapping"` to instrument the TEST
# build for source-coverage measurement (how much of the project the test suite actually exercises —
# a quality signal for the oracle; complements the anti-reward-hack sabotage check). APPEND it to the
# test build's compile+link flags in step 3 (NOT the fuzz build); after `test.sh` runs, merge with
# `llvm-profdata` and report with `llvm-cov`. Empty value is honored (`=`, not `:=`).
: "${COVERAGE_FLAGS=}"
export SANITIZER_FLAGS DEBUG_FLAGS RUST_DEBUG_FLAGS GO_DEBUG_FLAGS CC CXX LIB_FUZZING_ENGINE MAYHEM_JOBS COVERAGE_FLAGS

cd "$SRC"

# uvm32 is plain C with no dependencies: compile the library once per engine with the sanitizer + DWARF-3
# flags so the fuzzed code (uvm32.c, mini-rv32ima.h) is instrumented, then link each harness.
MEM=-DUVM32_MEMORY_SIZE=4096
INC="-Iuvm32 -Icommon"
OUT=/mayhem
mkdir -p "$OUT"

$CC $SANITIZER_FLAGS $DEBUG_FLAGS -c mayhem/lsan_off.cc -o "$OUT/lsan_off.o"
# Two object sets: *.o carries SanCov (-fsanitize=fuzzer-no-link) for the libFuzzer binaries, *.sa.o is plain
# (sanitizers only) for the -standalone reproducers, which have no coverage runtime.
SAN_COV="-fsanitize=fuzzer-no-link"
$CC $SANITIZER_FLAGS $SAN_COV $DEBUG_FLAGS -O1 $MEM $INC -c uvm32/uvm32.c -o "$OUT/uvm32.o"
$CC $SANITIZER_FLAGS $DEBUG_FLAGS -O1 $MEM $INC -c uvm32/uvm32.c -o "$OUT/uvm32.sa.o"
$CC $SANITIZER_FLAGS $DEBUG_FLAGS -c "$STANDALONE_FUZZ_MAIN" -o "$OUT/standalone_main.o"

for h in fuzz_uvm fuzz_load; do
  $CC $SANITIZER_FLAGS $SAN_COV $DEBUG_FLAGS -O1 $MEM $INC -c "mayhem/$h.c" -o "$OUT/$h.o"
  $CC $SANITIZER_FLAGS $DEBUG_FLAGS -O1 $MEM $INC -c "mayhem/$h.c" -o "$OUT/$h.sa.o"
  $CC $SANITIZER_FLAGS $DEBUG_FLAGS $LIB_FUZZING_ENGINE "$OUT/$h.o" "$OUT/uvm32.o" "$OUT/lsan_off.o" -o "$OUT/$h"
  $CC $SANITIZER_FLAGS $DEBUG_FLAGS "$OUT/$h.sa.o" "$OUT/standalone_main.o" "$OUT/uvm32.sa.o" "$OUT/lsan_off.o" -o "$OUT/$h-standalone"
done

# Upstream's own AFL++ persistent harness (hosts/fuzz/fuzz.c), kept as an AFL target. The project is rebuilt
# with afl-clang-fast so the fuzzed code is AFL-instrumented.
AFL_USE_ASAN= AFL_USE_UBSAN= afl-clang-fast $SANITIZER_FLAGS $DEBUG_FLAGS -O1 $MEM $INC \
  uvm32/uvm32.c hosts/fuzz/fuzz.c "$OUT/lsan_off.o" -o "$OUT/host-fuzz"

# Test oracle: NORMAL flags, no sanitizers. Runs precompiled guest ROMs and asserts what they do.
$CC -O2 -std=c99 -Wall $COVERAGE_FLAGS $MEM $INC uvm32/uvm32.c mayhem/selftest.c -o "$OUT/uvm32_selftest"

# Upstream's Unity suites (test/Makefile TESTS; the `ci` badge target is skipped). Each suite's guest ROM is
# cross-compiled (gcc-riscv64-unknown-elf), its runner generated with ruby, and the test binary built with
# normal flags and no sanitizers; mayhem/test.sh only runs the binaries. Coverage flags of upstream's Makefile
# (gcov) are left out.
UNITY_SUITES="basic_syscalls stackoverflow custom_syscall syscall_args meter extram badcode opcodes minirv32_internal"
mkdir -p "$OUT/unity-suites"
for t in $UNITY_SUITES; do
  d="test/$t"
  (cd "$d/rom" && make)
  mkdir -p "$d/test/test_runners"
  ruby test/unity/auto/generate_test_runner.rb "$d/test/tests.c" "$d/test/test_runners/tests_Runner.c"
  $CC -O0 -std=c99 -Wall -Werror $COVERAGE_FLAGS -DUVM32_MEMORY_SIZE=16384 \
    -Itest/unity/src -Iuvm32 -Icommon -I"$d/rom" -I"$d" \
    test/unity/src/unity.c "$d/test/tests.c" "$d/test/test_runners/tests_Runner.c" uvm32/uvm32.c "$d/rom/rom-header.c" \
    -o "$OUT/unity-suites/$t"
done
