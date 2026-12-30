#!/usr/bin/env bash
################################################################################
# Enhanced Log Collector v4.0
#
# A production-grade logging system with automatic rotation, compression,
# retention policies, and multiple output formats.
#
# Author: Yash Shrivastava
# Copyright: © 2026 Yash Shrivastava
# License: MIT
# Version: 4.0.0
# Repository: https://github.com/yashshrivastava2206/enhanced-log-collector
#
# v4 keeps the v3 command line, configuration keys and directory layout, and
# fixes the defects found in v2/v3 (see CHANGELOG.md for the full list).
################################################################################

# Guard against double-sourcing and old Bash versions
if [[ -n "${__LC_V4_LOADED:-}" ]]; then
    return 0 2>/dev/null || exit 0
fi
if (( BASH_VERSINFO[0] < 4 || (BASH_VERSINFO[0] == 4 && BASH_VERSINFO[1] < 2) )); then
    echo "Enhanced Log Collector requires Bash 4.2 or newer (found ${BASH_VERSION})" >&2
    return 1 2>/dev/null || exit 1
fi
__LC_V4_LOADED=1

################################################################################
# SCRIPT METADATA
################################################################################
SCRIPT_VERSION="4.0.0"            # single source of truth; bump here (make bump)
readonly LC_VERSION="$SCRIPT_VERSION"
readonly SCRIPT_NAME="${BASH_SOURCE[0]##*/}"
# shellcheck disable=SC2034
readonly SCRIPT_PID=$$

################################################################################
# EXIT CODES
################################################################################
# shellcheck disable=SC2034
readonly EXIT_SUCCESS=0
readonly EXIT_INVALID_ARGS=1
readonly EXIT_PERMISSION_DENIED=2
readonly EXIT_DISK_SPACE_ERROR=3
readonly EXIT_CONFIG_ERROR=4
readonly EXIT_EMAIL_ERROR=5
readonly EXIT_RATE_LIMIT=6

################################################################################
# DEFAULT CONFIGURATION
#
# Precedence (highest first): command-line options > environment variables >
# configuration file > built-in defaults.
################################################################################
declare -gA CFG_DEFAULTS=(
    [BASE_LOG_DIR]="/var/log"
    [DEFAULT_OWNER]="postgres:postgres"
    [MAX_LOG_SIZE_MB]=100
    [LOG_RETENTION_DAYS]=30
    [ARCHIVE_RETENTION_DAYS]=90
    [ENABLE_COMPRESSION]=true
    [COMPRESSION_LEVEL]=6
    [ASYNC_COMPRESSION]=true
    [DEFAULT_OUTPUT_FORMAT]="plain"
    [ENABLE_JSON_FORMAT]=false
    [ENABLE_STRUCTURED_LOGGING]=false
    [ENABLE_CONSOLE_OUTPUT]=false
    [ENABLE_SYSLOG]=false
    [SYSLOG_FACILITY]="local0"
    [SYSLOG_SERVER]=""
    [ENABLE_EMAIL_ALERTS]=false
    [ALERT_EMAIL]=""
    [ALERT_LEVELS]="FATAL,CRITICAL"
    [EMAIL_SUBJECT_PREFIX]="[LOG-ALERT]"
    [EMAIL_FROM]=""
    [ENABLE_RATE_LIMIT]=true
    [RATE_LIMIT_MAX]=10000
    [RATE_LIMIT_WINDOW]=60
    [RATE_LIMIT_ACTION]="sample"
    [ENABLE_SAMPLING]=false
    [SAMPLE_RATE]=100
    [SAMPLE_EXEMPT_LEVELS]="ERROR,CRITICAL,FATAL"
    [SANITIZE_INPUT]=true
    [MAX_TASK_NAME_LENGTH]=100
    [MAX_MESSAGE_LENGTH]=65536
    [MIN_FREE_DISK_MB]=1024
    [DISK_WARNING_THRESHOLD]=80
    [DISK_CRITICAL_THRESHOLD]=90
    [DISK_CRITICAL_ACTION]="cleanup"
    [ENABLE_SIZE_CACHE]=true
    [SIZE_CACHE_TIMEOUT]=60
    [CLEANUP_CHECK_PROBABILITY]=1
    [LOG_FILE_PERMISSIONS]=640
    [LOG_DIR_PERMISSIONS]=750
    [VALIDATE_CONFIG_PERMISSIONS]=true
    [ENABLE_HEALTH_CHECK]=false
    [HEALTH_CHECK_FILE]="/var/run/logCollector.health"
    [HEALTH_CHECK_INTERVAL]=60
    [ENABLE_METRICS]=false
    [METRICS_FILE]="/var/log/logCollector_metrics.txt"
    [INCLUDE_STACK_TRACES]=false
    [MAX_STACK_TRACE_DEPTH]=10
    [TIMESTAMP_FORMAT]="iso8601"
    [CUSTOM_TIMESTAMP_FORMAT]="%Y-%m-%dT%H:%M:%S%z"
    [LOG_TIMEZONE]=""
    [CUSTOM_METADATA_ENABLED]=false
    [METADATA_ENVIRONMENT]=""
    [METADATA_DATACENTER]=""
    [METADATA_CLUSTER]=""
    [METADATA_VERSION]=""
    [DEBUG_MODE]=false
    [DEBUG_LOG_FILE]="/var/log/logCollector_debug.log"
    [LOG_CONFIG_ON_STARTUP]=false
    # Integrations that are accepted in config files but not implemented here
    [ENABLE_LOG_STREAMING]=false
    [ENABLE_ELASTICSEARCH]=false
    [ENABLE_SPLUNK]=false
    [ENABLE_DATADOG]=false
)

# Keys whose value must be a non-negative integer
readonly NUMERIC_KEYS="MAX_LOG_SIZE_MB LOG_RETENTION_DAYS ARCHIVE_RETENTION_DAYS COMPRESSION_LEVEL RATE_LIMIT_MAX RATE_LIMIT_WINDOW SAMPLE_RATE MAX_TASK_NAME_LENGTH MAX_MESSAGE_LENGTH MIN_FREE_DISK_MB DISK_WARNING_THRESHOLD DISK_CRITICAL_THRESHOLD SIZE_CACHE_TIMEOUT CLEANUP_CHECK_PROBABILITY HEALTH_CHECK_INTERVAL MAX_STACK_TRACE_DEPTH"

# Keys that hold secrets and are masked by --show-config
readonly SECRET_KEYS=" SPLUNK_TOKEN DATADOG_API_KEY "

# Values that came from the environment win over the configuration file
declare -gA ENV_OVERRIDE=()

lc_snapshot_env() {
    local k
    for k in "${!CFG_DEFAULTS[@]}"; do
        if [[ -n "${!k+x}" ]]; then
            ENV_OVERRIDE[$k]="${!k}"
        fi
    done
}

lc_apply_defaults() {
    local k
    for k in "${!CFG_DEFAULTS[@]}"; do
        if [[ -z "${!k+x}" ]]; then
            printf -v "$k" '%s' "${CFG_DEFAULTS[$k]}"
        fi
    done
}

lc_restore_env() {
    local k
    for k in "${!ENV_OVERRIDE[@]}"; do
        printf -v "$k" '%s' "${ENV_OVERRIDE[$k]}"
    done
}

################################################################################
# LOG LEVELS
################################################################################
declare -gA LOG_LEVEL_VALUES=(
    [DEBUG]=0
    [INFO]=1
    [NOTICE]=2
    [WARNING]=3
    [ERROR]=4
    [CRITICAL]=5
    [FATAL]=6
)

declare -gA LOG_LEVEL_COLORS=(
    [DEBUG]='\033[0;36m'      # Cyan
    [INFO]='\033[0;32m'       # Green
    [NOTICE]='\033[0;34m'     # Blue
    [WARNING]='\033[0;33m'    # Yellow
    [ERROR]='\033[0;31m'      # Red
    [CRITICAL]='\033[1;31m'   # Bold Red
    [FATAL]='\033[1;35m'      # Bold Magenta
)
readonly COLOR_RESET='\033[0m'

################################################################################
# GLOBAL VARIABLES
################################################################################
declare -gA SIZE_CACHE=()
declare -gA METRICS=(
    [total_logs]=0
    [errors]=0
    [rotations]=0
    [compressions]=0
)

LOCK_HELD=0
JSON_ESC=""
TASK_NAME=""
SCRIPT_ID=""
MESSAGE=""
LEVEL=""
ARCHIVED_FILE=""

# Command-line options
OPT_CONFIG_FILE=""
OPT_USER=""
OPT_GROUP=""
OPT_PERMISSIONS=""
OPT_CONSOLE=false
OPT_JSON=false
OPT_PLAIN=false
OPT_SYSLOG=false
OPT_EMAIL=false
OPT_NO_FILE=false
OPT_STACKTRACE=false
OPT_NO_ROTATION=false
OPT_NO_COMPRESSION=false
OPT_QUIET=false
OPT_VERBOSE=false
OPT_DRY_RUN=false
OPT_FORCE=false
OPT_SHOW_CONFIG=false
OPT_VALIDATE=false
OPT_ACTION=""
OPT_ACTION_ARG=""
declare -gA OPT_METADATA=()
POSITIONAL=()

lc_snapshot_env
lc_apply_defaults

################################################################################
# UTILITY FUNCTIONS
################################################################################

# print_color COLOR MESSAGE [FD]   (colour only when the target is a terminal)
print_color() {
    local color="$1" message="$2" fd="${3:-1}"
    if [[ -t "$fd" && -z "${NO_COLOR:-}" ]]; then
        printf '%b%s%b\n' "$color" "$message" "$COLOR_RESET" >&"$fd"
    else
        printf '%s\n' "$message" >&"$fd"
    fi
}

log_internal() {
    local level="$1" message="$2"

    if [[ "$DEBUG_MODE" == "true" && -n "$DEBUG_LOG_FILE" && "$OPT_DRY_RUN" != "true" ]]; then
        printf '%(%Y-%m-%dT%H:%M:%S%z)T [%s] %s\n' -1 "$level" "$message" \
            >> "$DEBUG_LOG_FILE" 2>/dev/null || true
    fi

    [[ "$OPT_QUIET" == "true" ]] && return 0

    case "$level" in
        ERROR|CRITICAL|FATAL)
            print_color "${LOG_LEVEL_COLORS[ERROR]}" "[$level] $message" 2
            ;;
        *)
            [[ "$OPT_VERBOSE" == "true" ]] && print_color "${LOG_LEVEL_COLORS[DEBUG]}" "[$level] $message" 2
            ;;
    esac
    return 0
}

die() {
    local message="$1"
    local exit_code="${2:-$EXIT_INVALID_ARGS}"
    print_color "${LOG_LEVEL_COLORS[FATAL]}" "FATAL: $message" 2
    exit "$exit_code"
}

warn() {
    print_color "${LOG_LEVEL_COLORS[WARNING]}" "WARNING: $1" 2
}

################################################################################
# HELP AND USAGE
################################################################################

show_version() {
    cat << EOF
Enhanced Log Collector v${SCRIPT_VERSION}
Author: Yash Shrivastava
Copyright: © 2026 Yash Shrivastava
License: MIT
EOF
}

show_help() {
    cat << 'EOF'
╔══════════════════════════════════════════════════════════════════════════╗
║              Enhanced Log Collector v4.0 - User Guide                   ║
║              Author: Yash Shrivastava                                    ║
╚══════════════════════════════════════════════════════════════════════════╝

SYNOPSIS
    logCollector.sh [OPTIONS] <task> <script> <level> <message>

DESCRIPTION
    A production-grade logging system with automatic rotation, compression,
    retention policies, and multiple output formats.

REQUIRED ARGUMENTS
    <task>          Task name or category (e.g., 'backup', 'maintenance')
    <script>        Script name or source identifier (e.g., 'backup.sh');
                    only the file name part is used if a path is given
    <level>         Log level (see LOG LEVELS below, case-insensitive)
    <message>       Log message text. Extra words are joined with spaces, so
                    an unquoted message still works. Use '--' before a
                    message that starts with a dash.

LOG LEVELS (severity order: low → high)
    DEBUG           Detailed debugging information
    INFO            General informational messages
    NOTICE          Normal but significant events
    WARNING         Warning messages
    ERROR           Error conditions
    CRITICAL        Critical conditions requiring attention
    FATAL           Fatal errors causing termination

GENERAL OPTIONS
    -h, --help              Show this help message
    -v, --version           Show version information
    -V, --verbose           Enable verbose output
    -q, --quiet             Suppress all output except errors
    -n, --dry-run           Show what would be done without doing it

CONFIGURATION OPTIONS
    -c, --config FILE       Use specified configuration file
                            Default: /etc/logCollector.conf
                            Use 'none' to ignore all configuration files
    --show-config           Display current configuration and exit
    --validate              Validate configuration and exit

OUTPUT FORMAT OPTIONS
    --console               Display output on console with colors
    --json                  Format output as JSON (one object per line)
    --syslog                Send to syslog
    --plain                 Use plain text format (default)

OUTPUT DESTINATION OPTIONS
    --email                 Send email alert for this message
    --no-file               Don't write to file (console/syslog only)

LOG MANAGEMENT OPTIONS
    --no-rotation           Disable log rotation for this write
    --no-compression        Disable compression for rotated logs
    -f, --force             Skip disk-space and rate-limit checks

METADATA OPTIONS
    -m, --metadata KEY=VALUE    Add custom metadata field
                                Can be used multiple times
                                Example: -m env=prod -m user=admin

PERMISSION OPTIONS
    -u, --user USER         Set file owner user
    -g, --group GROUP       Set file owner group
    --permissions MODE      Set file permissions (octal)

DEBUGGING OPTIONS
    --stacktrace            Include stack trace in log
    --debug                 Enable debug mode

MAINTENANCE OPTIONS
    --cleanup [TASK]        Run cleanup for task (or all if not specified)
    --rotate [TASK]         Force rotation for task
    --compress [TASK]       Force compression of archives

EXAMPLES
    Basic logging:
        logCollector.sh backup backup.sh INFO "Backup started"

    With console output:
        logCollector.sh backup backup.sh INFO "Processing..." --console

    JSON format with metadata:
        logCollector.sh api api.py ERROR "Request failed" \
            --json --metadata status=500 --metadata endpoint=/api/users

    Critical alert with email:
        logCollector.sh system monitor.sh FATAL "Disk full" \
            --email --stacktrace --console

    Custom config file:
        logCollector.sh -c /etc/logCollector.prod.conf \
            backup backup.sh INFO "Started"

    Multiple outputs:
        logCollector.sh backup backup.sh WARNING "Low disk space" \
            --console --syslog --email

    With custom ownership:
        logCollector.sh -u postgres -g postgres \
            database pg_backup.sh INFO "Backup complete"

    Dry run:
        logCollector.sh --dry-run backup backup.sh INFO "Test message"

MAINTENANCE EXAMPLES
    Cleanup old logs:
        logCollector.sh --cleanup backup

    Force log rotation:
        logCollector.sh --rotate backup

    Compress all archives:
        logCollector.sh --compress backup

    Validate configuration:
        logCollector.sh --validate

    Show current config:
        logCollector.sh --show-config

INTEGRATION EXAMPLES
    In bash scripts:
        #!/bin/bash
        LOG="./logCollector.sh"

        log() {
            $LOG "myapp" "$0" "$1" "$2" --console "${@:3}"
        }

        log INFO "Application started"
        log ERROR "Connection failed" --metadata retry=3

    In cron jobs:
        0 2 * * * /opt/scripts/logCollector.sh \
            backup cron INFO "Daily backup started" --syslog

    With systemd:
        ExecStart=/usr/bin/logCollector.sh \
            myservice service.sh INFO "Service started" --console

ENVIRONMENT VARIABLES
    Any configuration key may be set in the environment (for example
    BASE_LOG_DIR or MAX_LOG_SIZE_MB). Environment values override the
    configuration file; command-line options override both.

    LOG_COLLECTOR_ENV       Environment name (production, staging, dev)
                            Loads /etc/logCollector.<env>.conf

    LOG_COLLECTOR_CONFIG    Override config file path ('none' = no config)

    BASE_LOG_DIR            Override base log directory

DIRECTORY STRUCTURE
    /var/log/<task>/
    ├── current/           Active log files
    │   └── <script>_YYYY-MM-DD.log
    ├── archive/           Rotated & compressed logs
    │   └── <script>_YYYY-MM-DD_YYYYMMDD_HHMMSS.log.gz
    ├── .lock              Lock file (serialises writers and rotation)
    └── .ratelimit         Rate-limit state

CONFIGURATION FILES
    /etc/logCollector.conf              Default configuration
    /etc/logCollector.production.conf   Production environment
    /etc/logCollector.development.conf  Development environment
    /etc/logCollector.staging.conf      Staging environment

    A configuration file must be owned by root (or the invoking user) and
    must not be writable by group or others (VALIDATE_CONFIG_PERMISSIONS).

LOG ROTATION
    - Automatic rotation when file reaches MAX_LOG_SIZE_MB (default: 100MB,
      0 disables size-based rotation)
    - Daily rotation (new file per day)
    - Compressed archives (gzip)
    - Configurable retention policies
    - Writers and rotation are serialised with flock

RETENTION POLICIES
    - Uncompressed logs: LOG_RETENTION_DAYS (default: 30); older daily files
      in current/ are moved to archive/
    - Compressed archives: ARCHIVE_RETENTION_DAYS (default: 90)
    - Automatic cleanup of expired logs

RATE LIMITING
    - Prevents log flooding (state is shared between invocations)
    - Configurable limits: RATE_LIMIT_MAX per RATE_LIMIT_WINDOW
    - Actions: drop, sample, or block

SECURITY FEATURES
    - Input sanitization (control characters, length limits)
    - Log-injection protection (one entry per line)
    - Configurable file permissions
    - Ownership management
    - Path traversal prevention (always on)

HEALTH & MONITORING
    - Health check file updates
    - Cumulative metrics collection
    - Disk space monitoring

NOT IMPLEMENTED
    ENABLE_LOG_STREAMING, ENABLE_ELASTICSEARCH, ENABLE_SPLUNK and
    ENABLE_DATADOG are accepted in configuration files for compatibility
    but have no effect; --validate reports them.

FILES
    /etc/logCollector.conf          Configuration file
    /var/log/<task>/                Log directory structure
    /var/run/logCollector.health    Health check file
    /var/log/logCollector_metrics.txt    Metrics file

EXIT CODES
    0    Success
    1    Invalid arguments
    2    Permission denied
    3    Disk space error
    4    Configuration error
    5    Email error
    6    Rate limit exceeded

AUTHOR
    Written by Yash Shrivastava

COPYRIGHT
    Copyright © 2026 Yash Shrivastava
    License: MIT

REPORTING BUGS
    Report bugs to: https://github.com/yashshrivastava2206/enhanced-log-collector/issues

SEE ALSO
    logger(1), syslog(3), logrotate(8)

EOF
}

show_quick_help() {
    cat << EOF
Usage: $SCRIPT_NAME [OPTIONS] <task> <script> <level> <message>

Quick Examples:
  $SCRIPT_NAME backup backup.sh INFO "Backup started"
  $SCRIPT_NAME api app.py ERROR "Failed" --console --json
  $SCRIPT_NAME system monitor FATAL "Critical" --email --stacktrace

Options:
  -h, --help              Show full help
  -v, --version           Show version
  -c, --config FILE       Config file
  --console               Console output
  --json                  JSON format
  --email                 Send email alert
  -m, --metadata K=V      Add metadata

For full documentation: $SCRIPT_NAME --help
EOF
}

################################################################################
# CONFIGURATION MANAGEMENT
################################################################################

# Print the config file with CRs removed and any SCRIPT_VERSION assignment
# dropped (the collector owns its own version).
_config_filtered() {
    tr -d '\r' < "$1" | grep -vE '^[[:space:]]*(readonly[[:space:]]+|declare[[:space:]]+-r[[:space:]]+)?SCRIPT_VERSION='
}

check_config_permissions() {
    local file="$1" mode owner

    [[ "$VALIDATE_CONFIG_PERMISSIONS" == "true" ]] || return 0

    mode=$(stat -c '%a' "$file" 2>/dev/null || stat -f '%Lp' "$file" 2>/dev/null) || return 0
    owner=$(stat -c '%u' "$file" 2>/dev/null || stat -f '%u' "$file" 2>/dev/null) || return 0
    [[ "$mode" =~ ^[0-7]+$ ]] || return 0

    if (( (8#$mode & 8#022) != 0 )); then
        die "Refusing to load configuration writable by group/others: $file (mode $mode)" $EXIT_PERMISSION_DENIED
    fi
    if [[ "$owner" != "0" && "$owner" != "$EUID" ]]; then
        die "Refusing to load configuration owned by another user: $file" $EXIT_PERMISSION_DENIED
    fi
}

load_configuration() {
    local config_file="${OPT_CONFIG_FILE:-${LOG_COLLECTOR_CONFIG:-}}"

    # Auto-detect config file
    if [[ -z "$config_file" ]]; then
        local env="${LOG_COLLECTOR_ENV:-production}"

        if [[ -f "/etc/logCollector.${env}.conf" ]]; then
            config_file="/etc/logCollector.${env}.conf"
        elif [[ -f "/etc/logCollector.conf" ]]; then
            config_file="/etc/logCollector.conf"
        fi
    fi

    [[ "$config_file" == "none" ]] && return 0

    if [[ -n "$config_file" ]]; then
        if [[ ! -f "$config_file" ]]; then
            die "Configuration file not found: $config_file" $EXIT_CONFIG_ERROR
        fi

        if [[ ! -r "$config_file" ]]; then
            die "Cannot read configuration file: $config_file" $EXIT_PERMISSION_DENIED
        fi

        check_config_permissions "$config_file"

        bash -n <(_config_filtered "$config_file") 2>/dev/null \
            || die "Syntax error in configuration file: $config_file" $EXIT_CONFIG_ERROR

        log_internal "INFO" "Loading configuration from: $config_file"

        # shellcheck source=/dev/null
        source <(_config_filtered "$config_file")

        # Environment variables beat the file; the version is not configurable
        lc_restore_env
        SCRIPT_VERSION="$LC_VERSION"
    fi
}

_is_uint() { [[ "$1" =~ ^[0-9]+$ ]]; }

# Returns the number of problems found. Invalid numeric values fall back to
# their defaults so that logging keeps working.
validate_configuration() {
    local errors=0 k v

    if [[ -z "$BASE_LOG_DIR" ]]; then
        warn "BASE_LOG_DIR not set"
        BASE_LOG_DIR="${CFG_DEFAULTS[BASE_LOG_DIR]}"
        errors=$((errors + 1))
    fi

    for k in $NUMERIC_KEYS; do
        v="${!k}"
        if ! _is_uint "$v"; then
            warn "$k must be numeric: $v (using default ${CFG_DEFAULTS[$k]})"
            printf -v "$k" '%s' "${CFG_DEFAULTS[$k]}"
            errors=$((errors + 1))
        else
            printf -v "$k" '%d' "$((10#$v))"
        fi
    done

    if (( COMPRESSION_LEVEL < 1 || COMPRESSION_LEVEL > 9 )); then
        warn "COMPRESSION_LEVEL must be 1-9: $COMPRESSION_LEVEL"
        COMPRESSION_LEVEL=6; errors=$((errors + 1))
    fi
    if (( CLEANUP_CHECK_PROBABILITY > 100 )); then
        warn "CLEANUP_CHECK_PROBABILITY must be 0-100: $CLEANUP_CHECK_PROBABILITY"
        CLEANUP_CHECK_PROBABILITY=1; errors=$((errors + 1))
    fi
    if (( SAMPLE_RATE < 1 )); then SAMPLE_RATE=1; fi
    if (( RATE_LIMIT_WINDOW < 1 )); then RATE_LIMIT_WINDOW=1; fi

    case "$RATE_LIMIT_ACTION" in
        drop|sample|block) ;;
        *) warn "RATE_LIMIT_ACTION must be drop, sample or block: $RATE_LIMIT_ACTION"
           RATE_LIMIT_ACTION=sample; errors=$((errors + 1)) ;;
    esac

    case "$TIMESTAMP_FORMAT" in
        iso8601|unix|custom) ;;
        *) warn "TIMESTAMP_FORMAT must be iso8601, unix or custom: $TIMESTAMP_FORMAT"
           TIMESTAMP_FORMAT=iso8601; errors=$((errors + 1)) ;;
    esac

    if ! [[ "$LOG_FILE_PERMISSIONS" =~ ^[0-7]{3,4}$ ]]; then
        warn "LOG_FILE_PERMISSIONS must be octal: $LOG_FILE_PERMISSIONS"
        LOG_FILE_PERMISSIONS=640; errors=$((errors + 1))
    fi
    if ! [[ "$LOG_DIR_PERMISSIONS" =~ ^[0-7]{3,4}$ ]]; then
        warn "LOG_DIR_PERMISSIONS must be octal: $LOG_DIR_PERMISSIONS"
        LOG_DIR_PERMISSIONS=750; errors=$((errors + 1))
    fi

    if [[ "$ENABLE_EMAIL_ALERTS" == "true" ]] && [[ -z "$ALERT_EMAIL" ]]; then
        warn "Email alerts enabled but ALERT_EMAIL not set"
    fi

    if [[ "$OPT_VALIDATE" == "true" ]]; then
        for k in ENABLE_LOG_STREAMING ENABLE_ELASTICSEARCH ENABLE_SPLUNK ENABLE_DATADOG; do
            if [[ "${!k}" == "true" ]]; then
                warn "$k is enabled but not implemented in v${SCRIPT_VERSION}; it has no effect"
            fi
        done
        if [[ $errors -eq 0 ]]; then
            echo "✓ Configuration is valid"
            exit 0
        else
            die "Configuration has $errors error(s)" $EXIT_CONFIG_ERROR
        fi
    fi

    return "$errors"
}

show_configuration() {
    local k v
    cat << EOF
════════════════════════════════════════════════════════════════
 Current Configuration
════════════════════════════════════════════════════════════════
Version:                 $SCRIPT_VERSION
EOF
    while IFS= read -r k; do
        v="${!k}"
        if [[ "$SECRET_KEYS" == *" $k "* && -n "$v" ]]; then
            v="********"
        fi
        printf '%-24s %s\n' "${k}:" "${v:-<empty>}"
    done < <(printf '%s\n' "${!CFG_DEFAULTS[@]}" | sort)
    echo "════════════════════════════════════════════════════════════════"
}

################################################################################
# INPUT VALIDATION & SANITIZATION
################################################################################

# Sets LEVEL (upper-case). Exits on an invalid level.
validate_log_level() {
    local level="${1^^}"

    if [[ -z "$level" || ! -v "LOG_LEVEL_VALUES[$level]" ]]; then
        die "Invalid log level: '$1'. Valid levels: DEBUG INFO NOTICE WARNING ERROR CRITICAL FATAL" $EXIT_INVALID_ARGS
    fi
    LEVEL="$level"
}

# Sets TASK_NAME. Path traversal is rejected even when SANITIZE_INPUT=false.
sanitize_task_name() {
    local task="$1"

    if [[ "$task" == */* || "$task" == *..* || "$task" == "." ]]; then
        die "Invalid task name (path separators and '..' are not allowed): '$task'" $EXIT_INVALID_ARGS
    fi

    if [[ "$SANITIZE_INPUT" == "true" ]]; then
        task="${task//[^a-zA-Z0-9._-]/}"
        task="${task#"${task%%[!.-]*}"}"          # no leading dots or dashes
        task="${task:0:$MAX_TASK_NAME_LENGTH}"
    fi

    if [[ -z "$task" || "$task" == .* ]]; then
        die "Invalid task name after sanitization" $EXIT_INVALID_ARGS
    fi
    TASK_NAME="$task"
}

# Sets SCRIPT_ID: file-name part only, safe characters only.
sanitize_script_name() {
    local script="${1##*/}"

    script="${script//[^a-zA-Z0-9._-]/_}"
    script="${script#"${script%%[!.]*}"}"
    script="${script:0:$MAX_TASK_NAME_LENGTH}"
    [[ -z "$script" ]] && script="unknown"
    SCRIPT_ID="$script"
}

# Sets MESSAGE. Control characters are removed; newlines are kept here and
# encoded per output format later (one log entry is always one line).
sanitize_message() {
    local message="${1:0:$MAX_MESSAGE_LENGTH}"

    if [[ "$SANITIZE_INPUT" == "true" ]]; then
        message="${message//$'\r'/}"
        message="${message//$'\t'/ }"
        local line out="" first=1
        while IFS= read -r line || [[ -n "$line" ]]; do
            line="${line//[[:cntrl:]]/}"
            if (( first )); then out="$line"; first=0; else out+=$'\n'"$line"; fi
        done <<< "$message"
        message="$out"
    fi
    MESSAGE="$message"
}

# JSON-escape $1 into JSON_ESC (no subshell).
_json_esc() {
    local s="$1" out="" i ch
    s="${s//\\/\\\\}"
    s="${s//\"/\\\"}"
    s="${s//$'\n'/\\n}"
    s="${s//$'\r'/\\r}"
    s="${s//$'\t'/\\t}"
    if [[ "$s" =~ [[:cntrl:]] ]]; then
        for (( i = 0; i < ${#s}; i++ )); do
            ch="${s:i:1}"
            if [[ "$ch" =~ [[:cntrl:]] ]]; then
                printf -v ch '\\u%04x' "'$ch"
            fi
            out+="$ch"
        done
        s="$out"
    fi
    JSON_ESC="$s"
}

# Kept for compatibility with v3: prints the JSON-escaped value.
sanitize_metadata_value() {
    _json_esc "$1"
    printf '%s\n' "$JSON_ESC"
}

# Collapse a (possibly multi-line) value to a single plain-text line.
_one_line() {
    local s="$1"
    s="${s//$'\r'/}"
    s="${s//$'\n'/ | }"
    s="${s//[[:cntrl:]]/ }"
    printf '%s' "$s"
}

################################################################################
# LOCKING
################################################################################

acquire_lock() {
    local lockfile="$1"

    [[ "$OPT_DRY_RUN" == "true" ]] && return 0
    command -v flock >/dev/null 2>&1 || return 0

    ensure_state_file "$lockfile" || true
    exec 9>>"$lockfile" 2>/dev/null || { warn "Cannot open lock file: $lockfile"; return 1; }
    if ! flock -w 10 -x 9; then
        warn "Failed to acquire lock: $lockfile"
        exec 9>&-
        return 1
    fi
    LOCK_HELD=1
    return 0
}

release_lock() {
    if (( LOCK_HELD )); then
        flock -u 9 2>/dev/null || true
        exec 9>&-
        LOCK_HELD=0
    fi
    return 0
}

################################################################################
# OWNERSHIP
################################################################################

apply_ownership() {
    local path="$1" owner group

    (( EUID == 0 )) || return 0
    owner="${OPT_USER:-${DEFAULT_OWNER%%:*}}"
    group="${OPT_GROUP:-}"
    if [[ -z "$group" && "$DEFAULT_OWNER" == *:* ]]; then
        group="${DEFAULT_OWNER#*:}"
    fi
    [[ -n "$owner" ]] || return 0
    chown "${owner}${group:+:$group}" "$path" 2>/dev/null || true
}

# Create a state file (lock, rate-limit) with the same ownership as the logs so
# that the configured log owner can use it even if root created the directory.
ensure_state_file() {
    local path="$1"
    [[ -e "$path" ]] && return 0
    : >> "$path" 2>/dev/null || return 1
    chmod 660 "$path" 2>/dev/null || true
    apply_ownership "$path"
}

################################################################################
# DISK SPACE MANAGEMENT
################################################################################

check_disk_space() {
    local log_dir="$1"
    local required_mb="${2:-$MIN_FREE_DISK_MB}"
    local target="$log_dir" available_mb usage_pct

    while [[ ! -d "$target" && "$target" != "/" && "$target" != "." ]]; do
        target="$(dirname "$target")"
    done

    available_mb=$(df -Pm "$target" 2>/dev/null | awk 'NR==2 {print $4}')

    if ! _is_uint "${available_mb:-}"; then
        log_internal "WARNING" "Could not determine disk space for $log_dir"
        return 0
    fi

    if (( available_mb < required_mb )); then
        case "$DISK_CRITICAL_ACTION" in
            cleanup)
                warn "Low disk space (${available_mb}MB free), running emergency cleanup..."
                emergency_cleanup "$log_dir"
                ;;
            alert|ignore)
                warn "Low disk space: ${available_mb}MB available, ${required_mb}MB required"
                ;;
            *)
                die "Insufficient disk space: ${available_mb}MB available, ${required_mb}MB required" $EXIT_DISK_SPACE_ERROR
                ;;
        esac
    fi

    usage_pct=$(df -P "$target" 2>/dev/null | awk 'NR==2 {gsub("%","",$5); print $5}')
    if _is_uint "${usage_pct:-}"; then
        if (( usage_pct >= DISK_CRITICAL_THRESHOLD )); then
            warn "Disk usage critical: ${usage_pct}%"
        elif (( usage_pct >= DISK_WARNING_THRESHOLD )); then
            log_internal "WARNING" "Disk usage high: ${usage_pct}%"
        fi
    fi
    return 0
}

emergency_cleanup() {
    local log_dir="$1"

    [[ -d "$log_dir" ]] || return 0
    [[ "$OPT_DRY_RUN" == "true" ]] && { echo "[DRY-RUN] Would run emergency cleanup on $log_dir"; return 0; }

    log_internal "WARNING" "Running emergency cleanup on $log_dir"

    # Compress old uncompressed logs, then drop old archives
    find "$log_dir" -type f -name "*.log" -mtime +7 -exec gzip -- {} \; 2>/dev/null || true
    find "$log_dir" -type f -name "*.log.gz" -mtime +30 -delete 2>/dev/null || true
}

################################################################################
# RATE LIMITING
#
# State lives in <task>/.ratelimit ("<window_start> <count>") and is only
# touched while the task lock is held, so it is shared between invocations.
################################################################################

check_rate_limit() {
    local task="$1"
    local state="${BASE_LOG_DIR}/${task}/.ratelimit"
    local now win_start=0 count=0

    [[ "$ENABLE_RATE_LIMIT" == "true" ]] || return 0
    [[ "$OPT_FORCE" == "true" ]] && return 0

    printf -v now '%(%s)T' -1

    if [[ -r "$state" ]]; then
        read -r win_start count < "$state" 2>/dev/null || true
    fi
    if ! _is_uint "${win_start:-}" || ! _is_uint "${count:-}" \
        || (( now - win_start >= RATE_LIMIT_WINDOW )); then
        win_start=$now
        count=0
    fi

    count=$((count + 1))
    if [[ "$OPT_DRY_RUN" != "true" ]]; then
        ensure_state_file "$state" || true
        printf '%s %s\n' "$win_start" "$count" > "$state" 2>/dev/null || true
    fi

    if (( count > RATE_LIMIT_MAX )); then
        case "$RATE_LIMIT_ACTION" in
            drop)
                log_internal "WARNING" "Rate limit exceeded, dropping message"
                return 1
                ;;
            sample)
                # Keep every 100th message once the limit is exceeded
                if (( (count - RATE_LIMIT_MAX) % 100 == 0 )); then
                    log_internal "WARNING" "Rate limiting active (${count} messages in window)"
                    return 0
                fi
                return 1
                ;;
            block)
                warn "Rate limit exceeded, waiting..."
                sleep 1
                return 0
                ;;
        esac
    fi
    return 0
}

################################################################################
# DIRECTORY MANAGEMENT
################################################################################

create_log_structure() {
    local task_name="$1"
    local log_base="${BASE_LOG_DIR}/${task_name}"
    local dir

    for dir in "$log_base" "${log_base}/current" "${log_base}/archive"; do
        if [[ ! -d "$dir" ]]; then
            if [[ "$OPT_DRY_RUN" == "true" ]]; then
                echo "[DRY-RUN] Would create directory: $dir"
                continue
            fi

            mkdir -p "$dir" || die "Failed to create directory: $dir" $EXIT_PERMISSION_DENIED
            chmod "$LOG_DIR_PERMISSIONS" "$dir" 2>/dev/null || true
            apply_ownership "$dir"

            log_internal "INFO" "Created directory: $dir"
        fi
    done
}

################################################################################
# LOG ROTATION
################################################################################

_stat_size() {
    stat -c%s "$1" 2>/dev/null || stat -f%z "$1" 2>/dev/null || echo 0
}

get_file_size_cached() {
    local file="$1" now
    local cache_key="${file}_size" cache_time_key="${file}_time"

    if [[ "$ENABLE_SIZE_CACHE" != "true" ]]; then
        _stat_size "$file"
        return
    fi

    printf -v now '%(%s)T' -1
    if [[ -n "${SIZE_CACHE[$cache_time_key]:-}" ]]; then
        if (( now - SIZE_CACHE[$cache_time_key] < SIZE_CACHE_TIMEOUT )); then
            echo "${SIZE_CACHE[$cache_key]}"
            return
        fi
    fi

    local size
    size=$(_stat_size "$file")
    SIZE_CACHE[$cache_key]=$size
    SIZE_CACHE[$cache_time_key]=$now
    echo "$size"
}

check_rotation_needed() {
    local logfile="$1" size_bytes

    [[ -f "$logfile" ]] || return 1
    [[ "$OPT_NO_ROTATION" == "true" ]] && return 1
    (( MAX_LOG_SIZE_MB > 0 )) || return 1

    size_bytes=$(get_file_size_cached "$logfile")
    _is_uint "$size_bytes" || return 1
    (( size_bytes >= MAX_LOG_SIZE_MB * 1048576 ))
}

compress_file() {
    local file="$1"

    [[ "$ENABLE_COMPRESSION" == "true" && "$OPT_NO_COMPRESSION" != "true" ]] || return 0

    if [[ "$ASYNC_COMPRESSION" == "true" ]]; then
        ( gzip "-${COMPRESSION_LEVEL}" -- "$file" 2>/dev/null \
            && log_internal "INFO" "Compressed: ${file##*/}.gz" ) >/dev/null 2>&1 9>&- &
    else
        gzip "-${COMPRESSION_LEVEL}" -- "$file" \
            && log_internal "INFO" "Compressed: ${file##*/}.gz"
    fi
    METRICS[compressions]=$(( METRICS[compressions] + 1 ))
}

# Move SRC into ARCHIVE_DIR under a collision-free timestamped name, then
# compress it. Sets ARCHIVED_FILE.
archive_file() {
    local src="$1" archive_dir="$2" ts base dest n=0

    printf -v ts '%(%Y%m%d_%H%M%S)T' -1
    base="${src##*/}"
    base="${base%.log}"
    dest="${archive_dir}/${base}_${ts}.log"
    while [[ -e "$dest" || -e "${dest}.gz" ]]; do
        n=$((n + 1))
        dest="${archive_dir}/${base}_${ts}_${n}.log"
    done

    mv -- "$src" "$dest" || return 1
    chmod "$LOG_FILE_PERMISSIONS" "$dest" 2>/dev/null || true
    # shellcheck disable=SC2034
    ARCHIVED_FILE="$dest"
    compress_file "$dest"
}

rotate_log_file() {
    local logfile="$1" task_name="$2"
    local archive_dir="${BASE_LOG_DIR}/${task_name}/archive"
    local took_lock=false

    [[ -f "$logfile" ]] || return 0

    if [[ "$OPT_DRY_RUN" == "true" ]]; then
        echo "[DRY-RUN] Would rotate: $logfile"
        return 0
    fi

    if (( ! LOCK_HELD )); then
        acquire_lock "${BASE_LOG_DIR}/${task_name}/.lock" && took_lock=true
    fi

    mkdir -p "$archive_dir" 2>/dev/null || true
    log_internal "INFO" "Rotating log: $logfile"

    if archive_file "$logfile" "$archive_dir"; then
        unset "SIZE_CACHE[${logfile}_size]" "SIZE_CACHE[${logfile}_time]"
        METRICS[rotations]=$(( METRICS[rotations] + 1 ))
    else
        warn "Failed to rotate: $logfile"
    fi

    [[ "$took_lock" == "true" ]] && release_lock
    return 0
}

################################################################################
# LOG CLEANUP
################################################################################

cleanup_old_archives() {
    local task_name="$1"
    local task_dir="${BASE_LOG_DIR}/${task_name}"
    local archive_dir="${task_dir}/archive"
    local current_dir="${task_dir}/current"
    local f

    [[ -d "$archive_dir" ]] || return 0

    if [[ "$OPT_DRY_RUN" == "true" ]]; then
        echo "[DRY-RUN] Would cleanup archives in: $archive_dir"
        local old_gz old_log old_cur
        old_gz=$(find "$archive_dir" -type f -name "*.log.gz" -mtime +"${ARCHIVE_RETENTION_DAYS}" 2>/dev/null | wc -l)
        old_log=$(find "$archive_dir" -type f -name "*.log" -mtime +"${LOG_RETENTION_DAYS}" 2>/dev/null | wc -l)
        old_cur=$(find "$current_dir" -type f -name "*.log" -mtime +"${LOG_RETENTION_DAYS}" 2>/dev/null | wc -l)
        echo "[DRY-RUN] Would delete: ${old_gz} compressed, ${old_log} uncompressed; would archive ${old_cur} old daily file(s)"
        return 0
    fi

    log_internal "INFO" "Cleaning up old archives for: $task_name"

    # Daily files older than the retention period move into archive/
    if [[ -d "$current_dir" ]]; then
        while IFS= read -r -d '' f; do
            archive_file "$f" "$archive_dir"
        done < <(find "$current_dir" -maxdepth 1 -type f -name "*.log" -mtime +"${LOG_RETENTION_DAYS}" -print0 2>/dev/null)
    fi

    # Delete old compressed archives and old uncompressed archives
    find "$archive_dir" -type f -name "*.log.gz" -mtime +"${ARCHIVE_RETENTION_DAYS}" -delete 2>/dev/null || true
    find "$archive_dir" -type f -name "*.log" -mtime +"${LOG_RETENTION_DAYS}" -delete 2>/dev/null || true
    return 0
}

# Accept only simple task patterns for the maintenance commands
_valid_task_pattern() {
    local pattern="$1"
    [[ "$pattern" =~ ^[A-Za-z0-9._*?-]+$ && "$pattern" != *..* ]]
}

force_cleanup() {
    local task_pattern="${1:-*}" task_dir task_name

    _valid_task_pattern "$task_pattern" || die "Invalid task pattern: '$task_pattern'" $EXIT_INVALID_ARGS
    echo "Running cleanup for: $task_pattern"

    for task_dir in "${BASE_LOG_DIR}"/${task_pattern}; do
        if [[ -d "$task_dir/archive" ]]; then
            task_name="${task_dir##*/}"
            echo "  Cleaning: $task_name"
            cleanup_old_archives "$task_name"
        fi
    done

    echo "Cleanup complete"
}

force_rotation() {
    local task_pattern="${1:-*}" task_dir task_name logfile

    _valid_task_pattern "$task_pattern" || die "Invalid task pattern: '$task_pattern'" $EXIT_INVALID_ARGS
    echo "Forcing rotation for: $task_pattern"

    for task_dir in "${BASE_LOG_DIR}"/${task_pattern}; do
        if [[ -d "$task_dir/current" ]]; then
            task_name="${task_dir##*/}"
            echo "  Rotating: $task_name"

            for logfile in "$task_dir/current"/*.log; do
                [[ -f "$logfile" ]] && rotate_log_file "$logfile" "$task_name"
            done
        fi
    done

    # Give background compression a moment so the command's output is final
    wait
    echo "Rotation complete"
}

force_compression() {
    local task_pattern="${1:-*}" task_dir

    _valid_task_pattern "$task_pattern" || die "Invalid task pattern: '$task_pattern'" $EXIT_INVALID_ARGS
    echo "Forcing compression for: $task_pattern"

    for task_dir in "${BASE_LOG_DIR}"/${task_pattern}/archive; do
        if [[ -d "$task_dir" ]]; then
            echo "  Compressing: $task_dir"
            if [[ "$OPT_DRY_RUN" == "true" ]]; then
                echo "[DRY-RUN] Would compress *.log files in $task_dir"
            else
                find "$task_dir" -maxdepth 1 -type f -name "*.log" -exec gzip "-${COMPRESSION_LEVEL}" -- {} \; 2>/dev/null || true
            fi
        fi
    done

    echo "Compression complete"
}

################################################################################
# TIMESTAMPS & METADATA
################################################################################

get_timestamp() {
    local fmt ts

    case "$TIMESTAMP_FORMAT" in
        unix)   fmt='%s' ;;
        custom) fmt="$CUSTOM_TIMESTAMP_FORMAT" ;;
        *)      fmt='%Y-%m-%dT%H:%M:%S%z' ;;
    esac

    if [[ -n "$LOG_TIMEZONE" ]]; then
        TZ="$LOG_TIMEZONE" date "+$fmt"
    else
        printf -v ts "%($fmt)T" -1
        printf '%s\n' "$ts"
    fi
}

# Effective metadata = configured defaults overlaid with -m options.
# Prints "key<TAB>value" lines sorted by key.
collect_metadata() {
    local -A md=()
    local k
    local IFS=$' \t\n'

    if [[ "$CUSTOM_METADATA_ENABLED" == "true" ]]; then
        [[ -n "$METADATA_ENVIRONMENT" ]] && md[environment]="$METADATA_ENVIRONMENT"
        [[ -n "$METADATA_DATACENTER" ]]  && md[datacenter]="$METADATA_DATACENTER"
        [[ -n "$METADATA_CLUSTER" ]]     && md[cluster]="$METADATA_CLUSTER"
        [[ -n "$METADATA_VERSION" ]]     && md[version]="$METADATA_VERSION"
    fi
    for k in "${!OPT_METADATA[@]}"; do
        md[$k]="${OPT_METADATA[$k]}"
    done
    for k in $(printf '%s\n' "${!md[@]}" | sort); do
        printf '%s\t%s\n' "$k" "${md[$k]}"
    done
}

################################################################################
# LOG FORMATTING
################################################################################

# format_plain_log TS HOST SCRIPT LEVEL MESSAGE PID USER [METADATA-LINES]
format_plain_log() {
    local timestamp="$1" hostname="$2" script="$3" level="$4"
    local message="$5" pid="$6" user="$7" meta="${8:-}"
    local line k v pairs=""

    message=$(_one_line "$message")
    if [[ -n "$meta" ]]; then
        while IFS=$'\t' read -r k v; do
            [[ -n "$k" ]] && pairs+="${pairs:+ }${k}=$(_one_line "$v")"
        done <<< "$meta"
        [[ -n "$pairs" ]] && message+=" {${pairs}}"
    fi
    line="${timestamp} [${hostname}] [${script}] [PID:${pid}] [${user}] [${level}] ${message}"
    printf '%s\n' "$line"
}

# format_json_log TS HOST SCRIPT LEVEL MESSAGE PID USER [METADATA-LINES]
format_json_log() {
    local timestamp="$1" hostname="$2" script="$3" level="$4"
    local message="$5" pid="$6" user="$7" meta="${8:-}"
    local json k v first=true

    _json_esc "$timestamp"; json="{\"timestamp\": \"${JSON_ESC}\""
    _json_esc "$hostname";  json+=", \"hostname\": \"${JSON_ESC}\""
    _json_esc "$script";    json+=", \"script\": \"${JSON_ESC}\""
    _json_esc "$level";     json+=", \"level\": \"${JSON_ESC}\""
    _json_esc "$message";   json+=", \"message\": \"${JSON_ESC}\""
    json+=", \"pid\": ${pid}"
    _json_esc "$user";      json+=", \"user\": \"${JSON_ESC}\""
    _json_esc "$SCRIPT_VERSION"; json+=", \"version\": \"${JSON_ESC}\""

    if [[ -n "$meta" ]]; then
        json+=", \"metadata\": {"
        while IFS=$'\t' read -r k v; do
            [[ -z "$k" ]] && continue
            [[ "$first" != "true" ]] && json+=", "
            _json_esc "$k"; json+="\"${JSON_ESC}\": "
            _json_esc "$v"; json+="\"${JSON_ESC}\""
            first=false
        done <<< "$meta"
        json+="}"
    fi

    json+="}"
    printf '%s\n' "$json"
}

format_console_log() {
    local timestamp="$1" level="$2" message="$3" script="$4"
    local color="${LOG_LEVEL_COLORS[$level]}" reset="$COLOR_RESET"

    message=$(_one_line "$message")
    if [[ -t 1 && -z "${NO_COLOR:-}" ]]; then
        printf '%b[%s]%b %s [%s] %s\n' "$color" "$level" "$reset" "$timestamp" "$script" "$message"
    else
        printf '[%s] %s [%s] %s\n' "$level" "$timestamp" "$script" "$message"
    fi
}

################################################################################
# OUTPUT FUNCTIONS
################################################################################

write_to_file() {
    local logfile="$1" content="$2" existed=true

    if [[ "$OPT_DRY_RUN" == "true" ]]; then
        echo "[DRY-RUN] Would write to: $logfile"
        echo "[DRY-RUN] Content: $content"
        return 0
    fi

    [[ -e "$logfile" ]] || existed=false

    if ! printf '%s\n' "$content" >> "$logfile"; then
        warn "Failed to write to log file: $logfile"
        return 1
    fi

    if [[ "$existed" == "false" ]]; then
        chmod "$LOG_FILE_PERMISSIONS" "$logfile" 2>/dev/null || true
        apply_ownership "$logfile"
    fi

    METRICS[total_logs]=$(( METRICS[total_logs] + 1 ))
    return 0
}

send_to_syslog() {
    local level="$1" message="$2" script="$3" syslog_priority

    [[ "$ENABLE_SYSLOG" != "true" && "$OPT_SYSLOG" != "true" ]] && return 0

    case "$level" in
        DEBUG)    syslog_priority="debug" ;;
        INFO)     syslog_priority="info" ;;
        NOTICE)   syslog_priority="notice" ;;
        WARNING)  syslog_priority="warning" ;;
        ERROR)    syslog_priority="err" ;;
        CRITICAL) syslog_priority="crit" ;;
        FATAL)    syslog_priority="alert" ;;
        *)        syslog_priority="info" ;;
    esac

    if [[ "$OPT_DRY_RUN" == "true" ]]; then
        echo "[DRY-RUN] Would send to syslog: priority=${syslog_priority}, tag=${script}"
        return 0
    fi

    command -v logger >/dev/null 2>&1 || { log_internal "WARNING" "logger not found; syslog skipped"; return 0; }

    message=$(_one_line "$message")
    if [[ -n "$SYSLOG_SERVER" ]]; then
        logger -t "$script" -p "${SYSLOG_FACILITY}.${syslog_priority}" -n "$SYSLOG_SERVER" -- "$message" 2>/dev/null || true
    else
        logger -t "$script" -p "${SYSLOG_FACILITY}.${syslog_priority}" -- "$message" 2>/dev/null || true
    fi
}

send_email_alert() {
    local level="$1" message="$2" script="$3" hostname="$4" logfile="$5"
    local -a recipients=() valid=()
    local r subject body

    [[ "$ENABLE_EMAIL_ALERTS" != "true" && "$OPT_EMAIL" != "true" ]] && return 0
    [[ -z "$ALERT_EMAIL" ]] && return 0

    # --email forces an alert; otherwise only the configured ALERT_LEVELS alert
    if [[ "$OPT_EMAIL" != "true" ]]; then
        [[ ",${ALERT_LEVELS// /}," == *",${level},"* ]] || return 0
    fi

    IFS=', ' read -ra recipients <<< "$ALERT_EMAIL"
    for r in "${recipients[@]}"; do
        [[ "$r" =~ ^[A-Za-z0-9][A-Za-z0-9._%+@-]*$ ]] && valid+=("$r")
    done
    if (( ${#valid[@]} == 0 )); then
        warn "No valid alert recipients in ALERT_EMAIL"
        return $EXIT_EMAIL_ERROR
    fi

    subject="${EMAIL_SUBJECT_PREFIX} [${level}] ${hostname}: ${script}"
    subject="${subject//[[:cntrl:]]/ }"
    body="Alert Details:

Level:     ${level}
Script:    ${script}
Hostname:  ${hostname}
Time:      $(date)
Message:   $(_one_line "$message")

Recent log entries:
$(tail -20 "$logfile" 2>/dev/null || echo "No log file available")

--
Enhanced Log Collector v${SCRIPT_VERSION}
"

    if [[ "$OPT_DRY_RUN" == "true" ]]; then
        echo "[DRY-RUN] Would send email to: ${valid[*]}"
        echo "[DRY-RUN] Subject: $subject"
        return 0
    fi

    if command -v sendmail >/dev/null 2>&1; then
        {
            [[ -n "$EMAIL_FROM" ]] && printf 'From: %s\n' "${EMAIL_FROM//[[:cntrl:]]/}"
            printf 'To: %s\nSubject: %s\n\n%s\n' "$(IFS=,; echo "${valid[*]}")" "$subject" "$body"
        } | sendmail -t 2>/dev/null || { warn "Failed to send email alert"; return $EXIT_EMAIL_ERROR; }
    elif command -v mail >/dev/null 2>&1; then
        printf '%s\n' "$body" | mail -s "$subject" "${valid[@]}" 2>/dev/null \
            || { warn "Failed to send email alert"; return $EXIT_EMAIL_ERROR; }
    else
        warn "No mail command (sendmail/mail) available; alert not sent"
        return $EXIT_EMAIL_ERROR
    fi

    log_internal "INFO" "Email alert sent to: ${valid[*]}"
    return 0
}

################################################################################
# STACK TRACE
#
# When this file is sourced, the trace is the calling shell's function frames.
# When it runs as a command, the logger cannot see the caller's frames, so the
# trace is the chain of parent processes (what invoked the logger).
################################################################################

get_stack_trace() {
    local out="Stack Trace:" max="$MAX_STACK_TRACE_DEPTH" n=0 i
    local ppid="$PPID" line next args

    for (( i = 1; i < ${#FUNCNAME[@]} && n < max; i++ )); do
        [[ "${BASH_SOURCE[i]}" == "${BASH_SOURCE[0]}" ]] && continue
        out+=$'\n'"  at ${FUNCNAME[i]} (${BASH_SOURCE[i]}:${BASH_LINENO[i-1]})"
        n=$((n + 1))
    done

    if command -v ps >/dev/null 2>&1; then
        while (( n < max )) && _is_uint "$ppid" && (( ppid > 1 )); do
            line=$(ps -o ppid= -o args= -p "$ppid" 2>/dev/null) || break
            [[ -n "$line" ]] || break
            read -r next args <<< "$line"
            out+=$'\n'"  at ${args:0:120} (pid ${ppid})"
            n=$((n + 1))
            ppid="$next"
        done
    fi

    printf '%s\n' "$out"
}

################################################################################
# HEALTH CHECK & METRICS
################################################################################

update_health_check() {
    local now last=0

    [[ "$ENABLE_HEALTH_CHECK" == "true" ]] || return 0
    [[ "$OPT_DRY_RUN" == "true" ]] && return 0

    printf -v now '%(%s)T' -1
    if [[ -r "$HEALTH_CHECK_FILE" ]]; then
        read -r last < "$HEALTH_CHECK_FILE" 2>/dev/null || last=0
        _is_uint "$last" || last=0
        (( now - last < HEALTH_CHECK_INTERVAL )) && return 0
    fi

    mkdir -p "$(dirname "$HEALTH_CHECK_FILE")" 2>/dev/null || true
    printf '%s\n' "$now" > "$HEALTH_CHECK_FILE" 2>/dev/null || true
}

# Metrics are cumulative across invocations; the file is updated atomically
# under its own lock.
update_metrics() {
    [[ "$ENABLE_METRICS" == "true" ]] || return 0
    [[ "$OPT_DRY_RUN" == "true" ]] && return 0

    mkdir -p "$(dirname "$METRICS_FILE")" 2>/dev/null || true
    (
        if command -v flock >/dev/null 2>&1; then
            exec 8>>"${METRICS_FILE}.lock" && flock -w 5 -x 8
        fi
        declare -A cur=([total_logs]=0 [errors]=0 [rotations]=0 [compressions]=0)
        if [[ -r "$METRICS_FILE" ]]; then
            while read -r k v; do
                [[ -v "cur[$k]" ]] && _is_uint "${v:-}" && cur[$k]=$v
            done < "$METRICS_FILE"
        fi
        for k in "${!cur[@]}"; do
            cur[$k]=$(( cur[$k] + METRICS[$k] ))
        done
        {
            echo "# Log Collector Metrics"
            printf 'timestamp %(%s)T\n' -1
            echo "total_logs ${cur[total_logs]}"
            echo "errors ${cur[errors]}"
            echo "rotations ${cur[rotations]}"
            echo "compressions ${cur[compressions]}"
        } > "${METRICS_FILE}.$$" && mv -f "${METRICS_FILE}.$$" "$METRICS_FILE"
    ) 2>/dev/null || true
}

################################################################################
# MAIN LOGGING FUNCTION
################################################################################

collect_log() {
    local task_name="$1" script="$2" level="$3" message="$4"

    validate_log_level "$level"
    sanitize_task_name "$task_name"
    sanitize_script_name "$script"
    sanitize_message "$message"
    level="$LEVEL"; task_name="$TASK_NAME"; script="$SCRIPT_ID"; message="$MESSAGE"

    # Sampling (levels in SAMPLE_EXEMPT_LEVELS are always kept)
    if [[ "$ENABLE_SAMPLING" == "true" ]] \
        && [[ ",${SAMPLE_EXEMPT_LEVELS// /}," != *",${level},"* ]] \
        && (( SAMPLE_RATE > 1 && RANDOM % SAMPLE_RATE != 0 )); then
        return 0
    fi

    # Gather metadata
    local timestamp hostname pid=$$ user today
    timestamp=$(get_timestamp)
    hostname=$(hostname -f 2>/dev/null || hostname 2>/dev/null || echo "${HOSTNAME:-unknown}")
    user="${USER:-$(id -un 2>/dev/null || echo unknown)}"
    printf -v today '%(%Y-%m-%d)T' -1
    local log_base="${BASE_LOG_DIR}/${task_name}"
    local logfile="${log_base}/current/${script}_${today}.log"
    local meta_lines
    meta_lines=$(collect_metadata)

    # Stack trace: requested, or automatic for ERROR and above
    if [[ "$OPT_STACKTRACE" == "true" ]] \
        || { [[ "$INCLUDE_STACK_TRACES" == "true" ]] && (( LOG_LEVEL_VALUES[$level] >= LOG_LEVEL_VALUES[ERROR] )); }; then
        message+=$'\n'"$(get_stack_trace)"
    fi

    # Format log entry
    local use_json=false log_entry
    if [[ "$OPT_PLAIN" != "true" ]] && {
        [[ "$OPT_JSON" == "true" || "$ENABLE_JSON_FORMAT" == "true" || "$ENABLE_STRUCTURED_LOGGING" == "true" ]] \
        || [[ "${DEFAULT_OUTPUT_FORMAT,,}" == "json" ]]; }; then
        use_json=true
    fi
    if [[ "$use_json" == "true" ]]; then
        log_entry=$(format_json_log "$timestamp" "$hostname" "$script" "$level" "$message" "$pid" "$user" "$meta_lines")
    else
        log_entry=$(format_plain_log "$timestamp" "$hostname" "$script" "$level" "$message" "$pid" "$user" "$meta_lines")
    fi

    # File output: lock, rate-limit, rotate and write as one critical section
    local rc=0
    if [[ "$OPT_NO_FILE" != "true" ]]; then
        create_log_structure "$task_name"
        [[ "$OPT_FORCE" == "true" ]] || check_disk_space "$log_base"

        acquire_lock "${log_base}/.lock" || true
        if check_rate_limit "$task_name"; then
            if check_rotation_needed "$logfile"; then
                rotate_log_file "$logfile" "$task_name"
            fi
            write_to_file "$logfile" "$log_entry" || rc=$EXIT_PERMISSION_DENIED
        else
            rc=$EXIT_RATE_LIMIT
        fi
        release_lock

        if (( rc == EXIT_RATE_LIMIT )); then
            update_metrics
            return "$rc"
        fi
    fi

    # Console output
    if [[ "$OPT_CONSOLE" == "true" || "$ENABLE_CONSOLE_OUTPUT" == "true" ]]; then
        format_console_log "$timestamp" "$level" "$message" "$script"
    fi

    # Syslog
    send_to_syslog "$level" "$message" "$script"

    # Email
    send_email_alert "$level" "$message" "$script" "$hostname" "$logfile" || true

    if (( LOG_LEVEL_VALUES[$level] >= LOG_LEVEL_VALUES[ERROR] )); then
        METRICS[errors]=$(( METRICS[errors] + 1 ))
    fi

    # Periodic cleanup (CLEANUP_CHECK_PROBABILITY percent of invocations)
    if [[ "$OPT_NO_FILE" != "true" && "$OPT_DRY_RUN" != "true" ]] \
        && (( CLEANUP_CHECK_PROBABILITY > 0 && RANDOM % 100 < CLEANUP_CHECK_PROBABILITY )); then
        ( cleanup_old_archives "$task_name" ) >/dev/null 2>&1 9>&- &
    fi

    update_health_check
    update_metrics

    return "$rc"
}

################################################################################
# COMMAND LINE PARSING
#
# Results are stored in OPT_* globals and POSITIONAL (this function must not be
# run in a subshell).
################################################################################

_need_value() {
    # _need_value OPTION COUNT_OF_REMAINING_ARGS
    (( $2 >= 2 )) || die "Option $1 requires an argument" $EXIT_INVALID_ARGS
}

parse_arguments() {
    local -a args=()
    local a seen_dd=false

    # Accept --option=value for options that take a value
    for a in "$@"; do
        if [[ "$seen_dd" == "false" && "$a" =~ ^(--config|--user|--group|--metadata|--permissions)=(.*)$ ]]; then
            args+=("${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}")
        else
            [[ "$a" == "--" ]] && seen_dd=true
            args+=("$a")
        fi
    done
    set -- "${args[@]}"

    while [[ $# -gt 0 ]]; do
        case "$1" in
            -h|--help)
                show_help
                exit 0
                ;;
            -v|--version)
                show_version
                exit 0
                ;;
            -V|--verbose)   OPT_VERBOSE=true; shift ;;
            -q|--quiet)     OPT_QUIET=true; shift ;;
            -n|--dry-run)   OPT_DRY_RUN=true; shift ;;
            -c|--config)
                _need_value "$1" $#
                OPT_CONFIG_FILE="$2"
                shift 2
                ;;
            --show-config)  OPT_SHOW_CONFIG=true; shift ;;
            --validate)     OPT_VALIDATE=true; shift ;;
            --console)      OPT_CONSOLE=true; shift ;;
            --json)         OPT_JSON=true; OPT_PLAIN=false; shift ;;
            --plain)        OPT_PLAIN=true; OPT_JSON=false; shift ;;
            --syslog)       OPT_SYSLOG=true; shift ;;
            --email)        OPT_EMAIL=true; shift ;;
            --no-file)      OPT_NO_FILE=true; shift ;;
            --stacktrace)   OPT_STACKTRACE=true; shift ;;
            --no-rotation)  OPT_NO_ROTATION=true; shift ;;
            --no-compression) OPT_NO_COMPRESSION=true; shift ;;
            -f|--force)     OPT_FORCE=true; shift ;;
            -u|--user)
                _need_value "$1" $#
                OPT_USER="$2"
                shift 2
                ;;
            -g|--group)
                _need_value "$1" $#
                OPT_GROUP="$2"
                shift 2
                ;;
            --permissions)
                _need_value "$1" $#
                [[ "$2" =~ ^[0-7]{3,4}$ ]] || die "Invalid permissions (octal expected): $2" $EXIT_INVALID_ARGS
                OPT_PERMISSIONS="$2"
                shift 2
                ;;
            -m|--metadata)
                _need_value "$1" $#
                if [[ "$2" =~ ^([A-Za-z_][A-Za-z0-9_.-]*)=(.*)$ ]]; then
                    OPT_METADATA["${BASH_REMATCH[1]}"]="${BASH_REMATCH[2]}"
                else
                    warn "Ignoring invalid metadata (expected KEY=VALUE): $2"
                fi
                shift 2
                ;;
            --debug)
                DEBUG_MODE=true
                OPT_VERBOSE=true
                shift
                ;;
            --cleanup|--rotate|--compress)
                OPT_ACTION="${1#--}"
                if [[ -n "${2:-}" && "$2" != -* ]]; then
                    OPT_ACTION_ARG="$2"
                    shift
                fi
                shift
                ;;
            --)
                shift
                POSITIONAL+=("$@")
                break
                ;;
            -?*)
                # A dash-leading token in the message position is message text
                if (( ${#POSITIONAL[@]} == 3 )); then
                    POSITIONAL+=("$1")
                else
                    warn "Unknown option: $1"
                fi
                shift
                ;;
            *)
                POSITIONAL+=("$1")
                shift
                ;;
        esac
    done
}

################################################################################
# MAIN FUNCTION
################################################################################

apply_cli_overrides() {
    [[ -n "$OPT_PERMISSIONS" ]] && LOG_FILE_PERMISSIONS="$OPT_PERMISSIONS"
    return 0
}

main() {
    set -o pipefail

    parse_arguments "$@"
    load_configuration
    apply_cli_overrides

    if [[ "$OPT_SHOW_CONFIG" == "true" ]]; then
        show_configuration
        exit 0
    fi

    validate_configuration || true

    if [[ "$DEBUG_MODE" == "true" && "$LOG_CONFIG_ON_STARTUP" == "true" && -n "$DEBUG_LOG_FILE" ]]; then
        show_configuration >> "$DEBUG_LOG_FILE" 2>/dev/null || true
    fi

    # Maintenance operations
    case "$OPT_ACTION" in
        cleanup)  force_cleanup "${OPT_ACTION_ARG:-*}"; exit 0 ;;
        rotate)   force_rotation "${OPT_ACTION_ARG:-*}"; exit 0 ;;
        compress) force_compression "${OPT_ACTION_ARG:-*}"; exit 0 ;;
    esac

    if (( ${#POSITIONAL[@]} < 4 )); then
        show_quick_help
        exit $EXIT_INVALID_ARGS
    fi

    # Words after <level> are joined with spaces, like logger(1)
    local message="${POSITIONAL[3]}" i
    for (( i = 4; i < ${#POSITIONAL[@]}; i++ )); do
        message+=" ${POSITIONAL[i]}"
    done

    collect_log "${POSITIONAL[0]}" "${POSITIONAL[1]}" "${POSITIONAL[2]}" "$message"
    exit $?
}

################################################################################
# SCRIPT EXECUTION
################################################################################

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    main "$@"
fi
