#!/usr/bin/env bash
#
# mayhem/test.sh — known-answer probes of untrunc (upstream ships no test suite).
# Runs the normal-flag build ./untrunc (made by mayhem/build.sh) on the committed reference media in
# mayhem/ref/ and asserts exact parsed/repaired values: track list and atom layout, a repair of a
# truncated file (recovered durations + the rebuilt moov/mdat layout), -dyn repair of a PCM .mov,
# make-streamable (moov moved before mdat) and the raw atom lister. exit 0 = pass. PATCH-grade oracle: after an agent patches the source, the grader
# rebuilds (build.sh) then runs this. DELETE this file if the repo has no meaningful tests.
#
# IMPORTANT:
#  * Must assert BEHAVIOR/OUTPUT, not just exit status. The oracle has to check asserted values /
#    golden-output diffs / known-answer results — so a PATCH that "fixes" a bug by making the program
#    exit(0) (or any no-op) FAILS here. Running inputs and checking only "exit 0 / didn't crash" is
#    NOT a functional test (it's trivially reward-hackable) — use the project's real assertion suite.
#  * Do NOT build here — mayhem/build.sh already compiled the test suite (with the project's normal
#    flags). This script only RUNS the pre-built tests and reports counts. If the test runner is
#    missing, that's a build.sh bug — fail loudly rather than silently rebuilding.
#  * REQUIRED OUTPUT — a CTRF (https://ctrf.io) summary so Mayhem/the PATCH grader reads the counts:
#      - writes a CTRF JSON report to ${CTRF_REPORT:-$SRC/ctrf-report.json}, and
#      - prints a one-line `CTRF {...}` marker to stdout (same JSON, compact).
#    Only `results.summary` (with tests/passed/failed/pending/skipped/other) is required.
#    Use the emit_ctrf helper below; it computes tests = passed+failed+skipped and sets the exit
#    code (0 iff failed==0). Map your framework's output to passed/failed/skipped.
set -uo pipefail
[ -n "${SOURCE_DATE_EPOCH:-}" ] || unset SOURCE_DATE_EPOCH
: "${MAYHEM_JOBS:=$(nproc)}"   # build parallelism; env-overridable, falls back to nproc (use -j"$MAYHEM_JOBS")
cd "$SRC"

# emit_ctrf <tool> <passed> <failed> [skipped] [pending] [other]
# Writes a CTRF report (file + stdout `CTRF {...}` marker) and returns non-zero iff failed>0.
emit_ctrf() {
  local tool="$1" passed="$2" failed="$3" skipped="${4:-0}" pending="${5:-0}" other="${6:-0}"
  local tests=$(( passed + failed + skipped + pending + other ))
  cat > "${CTRF_REPORT:-$SRC/ctrf-report.json}" <<JSON
{
  "results": {
    "tool": { "name": "$tool" },
    "summary": {
      "tests": $tests,
      "passed": $passed,
      "failed": $failed,
      "pending": $pending,
      "skipped": $skipped,
      "other": $other
    }
  }
}
JSON
  printf 'CTRF {"results":{"tool":{"name":"%s"},"summary":{"tests":%d,"passed":%d,"failed":%d,"pending":%d,"skipped":%d,"other":%d}}}\n' \
    "$tool" "$tests" "$passed" "$failed" "$pending" "$skipped" "$other"
  [ "$failed" -eq 0 ]
}


U="$SRC/untrunc"
R="$SRC/mayhem/ref"
[ -x "$U" ] || { echo "missing $U — build.sh did not build the oracle binary" >&2; emit_ctrf untrunc-kat 0 1; exit 1; }
W="$(mktemp -d "${TMPDIR:-/tmp}/untrunc-test.XXXXXX")"
trap 'rm -rf "$W"' EXIT

pass=0 fail=0
# check <name> <file> <expected line...>: every expected line must appear verbatim in the file.
check() {
  local name="$1" file="$2"; shift 2
  local l ok=1
  for l in "$@"; do
    grep -qxF -- "$l" "$file" || { echo "FAIL $name: missing line: $l" >&2; ok=0; }
  done
  if [ $ok = 1 ]; then echo "PASS $name"; pass=$((pass+1)); else fail=$((fail+1)); fi
}

# 1) parse a healthy file: tracks + top-level atoms
"$U" -n -i "$R/ok.mp4" > "$W/info.txt" 2>&1
check info "$W/info.txt" \
  "  [0] soun by 'SoundHandler' (mp4a) <audio, aac>" \
  "  [1] vide by 'VideoHandler' (avc1) <video, h264>" \
  "mdat [40, 11921]" "moov [11961, 2298]" "      samples: 20 for: 1024"

# 2) repair: the first 9000 bytes of ok.mp4 (moov lost) against ok.mp4 as reference
head -c 9000 "$R/ok.mp4" > "$W/trunc.mp4"
"$U" -n -dst "$W/fixed.mp4" "$R/ok.mp4" "$W/trunc.mp4" > "$W/repair.txt" 2>&1
check repair "$W/repair.txt" \
  "Info: Duration of mp4a: 1s 346ms  (1346 ms)" "Info: Duration of avc1: 1s 600ms  (1600 ms)"
"$U" -n -i "$W/fixed.mp4" > "$W/fixed.txt" 2>&1
check repaired-layout "$W/fixed.txt" \
  "moov [32, 1838]" "mdat [1870, 8959]" "      samples: 16 for: 1024" "      samples: 58 for: 1024"

# 3) repair with dynamic chunk statistics, PCM (twos) + avc1 reference
head -c 25000 "$R/pcm.mov" > "$W/trunc.mov"
"$U" -n -dyn -dst "$W/fixed.mov" "$R/pcm.mov" "$W/trunc.mov" > "$W/dyn.txt" 2>&1
check repair-dyn "$W/dyn.txt" \
  "Info: Duration of avc1: 1s 500ms  (1500 ms)" "Info: Duration of twos: 1s 387ms  (1387 ms)"

# 4) make streamable: moov moved in front of mdat
cp "$R/ok.mp4" "$W/s.mp4"
"$U" -n -ms "$W/s.mp4" > "$W/ms.txt" 2>&1
"$U" -lsm "$W/s.mp4_streamable.mp4" > "$W/ms-lsm.txt" 2>&1
check streamable "$W/ms-lsm.txt" \
  "0:         2162 :        12923, width=       10761, [avc1, mp4a]                 (start=          32, moov_sz=        2122)" \
  "0:                                                                               (start=        2154, mdat_sz=       14219)"

# 5) raw atom lister on an HEVC file
"$U" -lsm "$R/hevc.mp4" > "$W/lsm.txt" 2>&1
check listm "$W/lsm.txt" \
  "0:           44 :           44, width=           0, [hev1]                       (start=        1486, moov_sz=        3372)" \
  "0:                                                                               (start=          36, mdat_sz=        1450)"

# 6) per-track statistics of the reference
"$U" -n -is "$R/ok.mp4" > "$W/is.txt" 2>&1
check stats "$W/is.txt" "chunk_distance_gcd_: 1" "pkt_sz_gcd_: 1" "n_mutual_patterns: 0" "avc1_mp4a (1->0) [0] (19)"

emit_ctrf untrunc-kat "$pass" "$fail"
