#!/bin/bash
################################################################################
# Command-line interface tests (v4)
################################################################################

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(dirname "$SCRIPT_DIR")"
LOG_SCRIPT="${REPO_DIR}/bin/logCollector-V4.sh"
TEST_OUTPUT="${SCRIPT_DIR}/output/cli"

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

"$LOG_SCRIPT" --version | grep -qF "$(cat "${REPO_DIR}/VERSION")"
test_result $? "--version"

"$LOG_SCRIPT" --help | grep -q "SYNOPSIS"
test_result $? "--help"

# Options after the message take effect (v3 lost them in a subshell)
out=$("$LOG_SCRIPT" 'cli' 'c.sh' 'INFO' 'console msg' --console 2>/dev/null)
[[ "$out" == *"console msg"* ]]
test_result $? "--console prints to stdout"

"$LOG_SCRIPT" 'cli' 'c.sh' 'INFO' 'opts first' >/dev/null 2>&1
out=$("$LOG_SCRIPT" --console 'cli' 'c.sh' 'INFO' 'options before' 2>/dev/null)
[[ "$out" == *"options before"* ]]
test_result $? "Options may precede the positional arguments"

# Dry run writes nothing
"$LOG_SCRIPT" --dry-run 'dry' 'd.sh' 'INFO' 'nothing' >/dev/null 2>&1
[[ ! -e "${TEST_OUTPUT}/dry" ]]
test_result $? "--dry-run creates nothing"

# --no-file
"$LOG_SCRIPT" --no-file 'nofile' 'n.sh' 'INFO' 'x' >/dev/null 2>&1
[[ ! -e "${TEST_OUTPUT}/nofile" ]]
test_result $? "--no-file writes no file"

# Unquoted words are joined; dash-leading message after --
"$LOG_SCRIPT" 'cli' 'j.sh' 'INFO' hello brave world 2>/dev/null
grep -q "hello brave world" "${TEST_OUTPUT}/cli/current/j.sh_${TODAY}.log"
test_result $? "Extra words are joined into the message"
"$LOG_SCRIPT" 'cli' 'j.sh' 'INFO' -- '-3 rows' 2>/dev/null
grep -q -- "-3 rows" "${TEST_OUTPUT}/cli/current/j.sh_${TODAY}.log"
test_result $? "Message starting with '-' is accepted"

# Lower-case level, metadata in plain output
"$LOG_SCRIPT" 'cli' 'm.sh' 'warning' 'meta' -m env=prod 2>/dev/null
grep -q "\[WARNING\] meta {env=prod}" "${TEST_OUTPUT}/cli/current/m.sh_${TODAY}.log"
test_result $? "Lower-case level and metadata in plain format"

# --plain overrides ENABLE_JSON_FORMAT
ENABLE_JSON_FORMAT=true "$LOG_SCRIPT" --plain 'cli' 'p.sh' 'INFO' 'plain wins' 2>/dev/null
! grep -q '^{' "${TEST_OUTPUT}/cli/current/p.sh_${TODAY}.log"
test_result $? "--plain overrides JSON default"

# --permissions
"$LOG_SCRIPT" --permissions 600 'cli' 'perm.sh' 'INFO' 'x' 2>/dev/null
[[ "$(stat -c %a "${TEST_OUTPUT}/cli/current/perm.sh_${TODAY}.log")" == "600" ]]
test_result $? "--permissions sets file mode"

# Maintenance commands
"$LOG_SCRIPT" --rotate cli 2>/dev/null | grep -q "Rotation complete"
test_result $? "--rotate"
sleep 1
[[ $(find "${TEST_OUTPUT}/cli/archive" -type f | wc -l) -ge 1 && -z "$(ls "${TEST_OUTPUT}/cli/current")" ]]
test_result $? "--rotate moved today's files to archive"
"$LOG_SCRIPT" --compress cli 2>/dev/null | grep -q "Compression complete"
test_result $? "--compress"
"$LOG_SCRIPT" --cleanup '../x' 2>/dev/null
[[ $? -ne 0 ]]
test_result $? "--cleanup rejects traversal patterns"

# Validation and exit codes
"$LOG_SCRIPT" --validate 2>/dev/null | grep -q "valid"
test_result $? "--validate"
MAX_LOG_SIZE_MB=abc "$LOG_SCRIPT" --validate >/dev/null 2>&1
[[ $? -eq 4 ]]
test_result $? "--validate exits 4 on invalid configuration"
"$LOG_SCRIPT" 'cli' 'x.sh' 'BOGUS' 'x' >/dev/null 2>&1
[[ $? -eq 1 ]]
test_result $? "Invalid level exits 1"

rm -rf "$TEST_OUTPUT"
echo ""
echo "CLI Tests: $TESTS_PASSED passed, $TESTS_FAILED failed"
[[ $TESTS_FAILED -eq 0 ]] && exit 0 || exit 1
