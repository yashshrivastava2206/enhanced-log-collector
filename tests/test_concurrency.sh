#!/bin/bash
################################################################################
# Concurrency, rotation and rate-limit tests (v4)
################################################################################

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(dirname "$SCRIPT_DIR")"
LOG_SCRIPT="${REPO_DIR}/bin/logCollector-V4.sh"
TEST_OUTPUT="${SCRIPT_DIR}/output/concurrency"

rm -rf "$TEST_OUTPUT"; mkdir -p "$TEST_OUTPUT"
export BASE_LOG_DIR="$TEST_OUTPUT"
export LOG_COLLECTOR_CONFIG=none MIN_FREE_DISK_MB=1

GREEN='\033[0;32m'; RED='\033[0;31m'; NC='\033[0m'
TESTS_PASSED=0; TESTS_FAILED=0
test_result() {
    if [[ $1 -eq 0 ]]; then echo -e "${GREEN}✓ $2${NC}"; TESTS_PASSED=$((TESTS_PASSED + 1))
    else echo -e "${RED}✗ $2${NC}"; TESTS_FAILED=$((TESTS_FAILED + 1)); fi
}
TODAY=$(date +%Y-%m-%d)

# 60 parallel writers: no lost or interleaved lines
for i in $(seq 1 60); do
    "$LOG_SCRIPT" 'conc' 'c.sh' 'INFO' "parallel message $i" 2>/dev/null &
done
wait
LOGFILE="${TEST_OUTPUT}/conc/current/c.sh_${TODAY}.log"
[[ $(wc -l < "$LOGFILE") -eq 60 && $(grep -c "parallel message" "$LOGFILE") -eq 60 ]]
test_result $? "60 parallel writers produce 60 intact lines"

# Rotation under load loses no entries (MAX 1 MB, ~2 KB messages)
export MAX_LOG_SIZE_MB=1 ASYNC_COMPRESSION=false
PAD=$(head -c 2000 /dev/zero | tr '\0' x)
for i in $(seq 1 12); do
    ( for j in $(seq 1 100); do "$LOG_SCRIPT" 'rot' 'r.sh' 'INFO' "w${i}-${j} $PAD" 2>/dev/null; done ) &
done
wait
ARCH=$(find "${TEST_OUTPUT}/rot/archive" -type f | wc -l)
TOTAL=0
for f in "${TEST_OUTPUT}"/rot/current/*.log; do TOTAL=$((TOTAL + $(wc -l < "$f"))); done
for f in "${TEST_OUTPUT}"/rot/archive/*.gz; do [[ -f "$f" ]] && TOTAL=$((TOTAL + $(gzip -dc "$f" | wc -l))); done
for f in "${TEST_OUTPUT}"/rot/archive/*.log; do [[ -f "$f" ]] && TOTAL=$((TOTAL + $(wc -l < "$f"))); done
[[ $ARCH -ge 1 && $TOTAL -eq 1200 ]]
test_result $? "Rotation under load: ${ARCH} archive(s), ${TOTAL}/1200 entries kept"
unset MAX_LOG_SIZE_MB ASYNC_COMPRESSION

# Rate limit is shared between invocations (drop action)
export RATE_LIMIT_MAX=5 RATE_LIMIT_WINDOW=60 RATE_LIMIT_ACTION=drop
for i in $(seq 1 8); do "$LOG_SCRIPT" 'rl' 'l.sh' 'INFO' "rl $i" 2>/dev/null; done
[[ $(wc -l < "${TEST_OUTPUT}/rl/current/l.sh_${TODAY}.log") -eq 5 ]]
test_result $? "Rate limit enforced across invocations (5 of 8 kept)"
"$LOG_SCRIPT" 'rl' 'l.sh' 'INFO' 'over' 2>/dev/null
[[ $? -eq 6 ]]
test_result $? "Rate-limited message exits with code 6"
"$LOG_SCRIPT" --force 'rl' 'l.sh' 'INFO' 'forced' 2>/dev/null
[[ $? -eq 0 ]]
test_result $? "--force bypasses rate limit"
unset RATE_LIMIT_MAX RATE_LIMIT_WINDOW RATE_LIMIT_ACTION

# Cleanup keeps the archive directory and prunes by age
"$LOG_SCRIPT" 'cl' 'k.sh' 'INFO' 'x' 2>/dev/null
touch -d '200 days ago' "${TEST_OUTPUT}/cl/archive/old_20200101_000000.log.gz"
"$LOG_SCRIPT" --cleanup 'cl' >/dev/null 2>&1
[[ -d "${TEST_OUTPUT}/cl/archive" && ! -e "${TEST_OUTPUT}/cl/archive/old_20200101_000000.log.gz" ]]
test_result $? "Cleanup removes expired archives and keeps archive/"

rm -rf "$TEST_OUTPUT"
echo ""
echo "Concurrency Tests: $TESTS_PASSED passed, $TESTS_FAILED failed"
[[ $TESTS_FAILED -eq 0 ]] && exit 0 || exit 1
