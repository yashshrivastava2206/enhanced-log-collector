#!/bin/bash
################################################################################
# Security and correctness regression tests (v4)
################################################################################

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(dirname "$SCRIPT_DIR")"
LOG_SCRIPT="${REPO_DIR}/bin/logCollector-V4.sh"
TEST_OUTPUT="${SCRIPT_DIR}/output/security"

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

# Path traversal in the task name is rejected and nothing is created outside
"$LOG_SCRIPT" '../../escape' 'x.sh' 'INFO' 'x' 2>/dev/null
rc=$?
[[ $rc -ne 0 && ! -e "${TEST_OUTPUT}/../../escape" ]]
test_result $? "Path traversal in task name rejected"

# Script names that are paths are reduced to the file name
"$LOG_SCRIPT" 'sec-path' '/opt/app/run.sh' 'INFO' 'from path' 2>/dev/null
[[ -f "${TEST_OUTPUT}/sec-path/current/run.sh_${TODAY}.log" ]]
test_result $? "Script path reduced to file name"

# JSON stays valid for quotes, backslashes and newlines
"$LOG_SCRIPT" 'sec-json' 'j.sh' 'INFO' $'he said "hi"\nback\\slash' --json -m 'k=v "q"' 2>/dev/null
if command -v python3 >/dev/null 2>&1; then
    python3 -c "
import json,sys
lines=open('${TEST_OUTPUT}/sec-json/current/j.sh_${TODAY}.log').read().splitlines()
assert len(lines)==1, 'one entry per line'
d=json.loads(lines[0]); assert d['message']=='he said \"hi\"\nback\\\\slash'; assert d['metadata']['k']=='v \"q\"'
" 2>/dev/null
    test_result $? "JSON output is valid and round-trips special characters"
else
    echo "  (python3 not found, JSON validity test skipped)"
fi

# Messages cannot forge extra plain-text entries
"$LOG_SCRIPT" 'sec-inj' 'i.sh' 'INFO' $'first\n2099-01-01T00:00:00+0000 [h] [fake] [PID:1] [root] [FATAL] forged' 2>/dev/null
[[ $(wc -l < "${TEST_OUTPUT}/sec-inj/current/i.sh_${TODAY}.log") -eq 1 ]]
test_result $? "Newlines cannot forge extra log entries"

# Shell metacharacters in the message are not executed
"$LOG_SCRIPT" 'sec-eval' 'e.sh' 'INFO' '$(touch '"${TEST_OUTPUT}"'/pwned); touch '"${TEST_OUTPUT}"'/pwned2' 2>/dev/null
[[ ! -e "${TEST_OUTPUT}/pwned" && ! -e "${TEST_OUTPUT}/pwned2" ]]
test_result $? "Shell metacharacters in message are not executed"

# Alert level match is exact (ERROR is not in FATAL,CRITICAL)
out=$(ALERT_EMAIL=a@example.com ENABLE_EMAIL_ALERTS=true "$LOG_SCRIPT" -n 'sec-mail' 'm.sh' 'ERROR' 'x' 2>&1)
[[ "$out" != *"Would send email"* ]]
test_result $? "Non-alert level does not send email"
out=$(ALERT_EMAIL=a@example.com ENABLE_EMAIL_ALERTS=true "$LOG_SCRIPT" -n 'sec-mail' 'm.sh' 'FATAL' 'x' 2>&1)
[[ "$out" == *"Would send email"* ]]
test_result $? "Alert level sends email"

# Environment overrides are honoured (v2 hard-coded them)
[[ -d "${TEST_OUTPUT}/sec-path" ]]
test_result $? "BASE_LOG_DIR from environment is honoured"

# Group/world-writable config files are refused
CONF="${TEST_OUTPUT}/bad.conf"; echo 'MAX_LOG_SIZE_MB=5' > "$CONF"; chmod 666 "$CONF"
LOG_COLLECTOR_CONFIG="" "$LOG_SCRIPT" -c "$CONF" 'sec-conf' 'c.sh' 'INFO' 'x' 2>/dev/null
[[ $? -eq 2 ]]
test_result $? "World-writable config refused (exit 2)"

# A config that sets SCRIPT_VERSION or uses CRLF still loads
CONF="${TEST_OUTPUT}/good.conf"; printf 'SCRIPT_VERSION="2.0.0"\r\nMAX_LOG_SIZE_MB=7\r\n' > "$CONF"; chmod 644 "$CONF"
out=$(LOG_COLLECTOR_CONFIG="" "$LOG_SCRIPT" -c "$CONF" --show-config 2>&1)
[[ "$out" == *"Version:                 $(cat "${REPO_DIR}/VERSION")"* && "$out" == *"MAX_LOG_SIZE_MB:"*"7"* ]]
test_result $? "Config with SCRIPT_VERSION and CRLF loads; version is not overridden by config"

# Environment beats config file
out=$(MAX_LOG_SIZE_MB=3 LOG_COLLECTOR_CONFIG="" "$LOG_SCRIPT" -c "$CONF" --show-config 2>&1)
[[ "$out" == *"MAX_LOG_SIZE_MB:"*"3"* ]]
test_result $? "Environment overrides configuration file"

rm -rf "$TEST_OUTPUT"
echo ""
echo "Security Tests: $TESTS_PASSED passed, $TESTS_FAILED failed"
[[ $TESTS_FAILED -eq 0 ]] && exit 0 || exit 1
