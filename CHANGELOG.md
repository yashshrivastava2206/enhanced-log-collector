# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

<<<<<<< HEAD
=======
## [4.0.0] - 2026-12-18

New script: `bin/logCollector-V4.sh` (replaces v2.0 `logCollector.sh` and the v3 prototype). Same command line,
configuration keys and directory layout as v3.

### Fixed
- Options were silently lost in v3 because argument parsing ran in a subshell, and the message was passed through
  `eval` (command injection). Parsing now happens in the main shell; nothing is `eval`ed.
- Settings are overridable from the environment (v2 hard-coded them, so the test suite wrote to `/var/log` and failed).
  Precedence: command line > environment > config file > defaults.
- JSON output is valid for quotes, backslashes, newlines and control characters (message, host, script, user and
  metadata keys/values are all escaped) and uses `"key": "value"` spacing.
- Plain-text entries are always one line; embedded newlines can no longer forge log entries.
- Task names containing `/` or `..` are rejected even when `SANITIZE_INPUT=false`; script names are reduced to a
  safe file name (`$0` paths no longer break the log path). `--cleanup/--rotate/--compress` patterns are validated.
- `ALERT_LEVELS` is matched exactly instead of as a substring regex.
- Writers and rotation share one `flock` per task; archive names are collision-free; the cleanup no longer deletes
  empty `archive/` directories; old daily files in `current/` are archived after `LOG_RETENTION_DAYS`.
- Rate limiting works across invocations (state in `<task>/.ratelimit`; v3 counted per process and never triggered).
- `--stacktrace` / `INCLUDE_STACK_TRACES` print a real trace (shell frames when sourced, otherwise the parent
  process chain); v3 lost the output in a pipeline subshell.
- Config files that set `SCRIPT_VERSION` (all shipped profiles do) no longer fail; CRLF config files load.
- `--plain`, `--no-file`, `--permissions`, `LOG_COLLECTOR_CONFIG` and `--option=value` are implemented (documented in
  v3 but ignored); unknown option no longer swallows the following argument.
- Metrics are cumulative across runs and count errors; `COMPRESSION_LEVEL` is honoured.
- `scripts/install.sh`, `upgrade.sh`, `validate.sh` referenced a missing `config/logCollector.conf.example`
  (added) and now install V4; `tools/*.sh` had CRLF line endings; tests had a size bug (never reached 1 MB).

### Added
- Config keys now honoured: `DEFAULT_OUTPUT_FORMAT`, `ENABLE_STRUCTURED_LOGGING`, `TIMESTAMP_FORMAT`,
  `CUSTOM_TIMESTAMP_FORMAT`, `LOG_TIMEZONE`, `EMAIL_FROM`, `ENABLE_SAMPLING`/`SAMPLE_*`, `INCLUDE_STACK_TRACES`,
  `MAX_STACK_TRACE_DEPTH`, `METADATA_*`/`CUSTOM_METADATA_ENABLED`, `DEBUG_LOG_FILE`, `LOG_CONFIG_ON_STARTUP`,
  `VALIDATE_CONFIG_PERMISSIONS`, `HEALTH_CHECK_INTERVAL`; `DISK_CRITICAL_ACTION=alert`.
- Metadata is shown in plain entries (`{key=value}`); unquoted message words are joined; `--` ends options.
- New tests: security, concurrency/rotation/rate-limit, CLI (62 assertions in total).

### Not implemented (accepted for compatibility, reported by `--validate`)
`ENABLE_LOG_STREAMING`, `ENABLE_ELASTICSEARCH`, `ENABLE_SPLUNK`, `ENABLE_DATADOG`, per-level `*_RETENTION_DAYS`
(files mix levels), `SMTP_SERVER`/`SMTP_PORT`, `METRICS_INTERVAL`, `MAX_COMPRESSION_JOBS` and the tuning flags in
the high-performance profile.

>>>>>>> feature/v4
## [2.0.0] - 2026-01-04

### Added
- Automatic log rotation (size and date-based)
- Gzip compression for archived logs
- Configurable retention policies
- JSON output format
- Colored console output with ANSI codes
- Syslog integration
- Email alerts for critical events
- Rich metadata support
- Stack trace capability
- External configuration file support
- Expanded to 7 log levels (DEBUG, INFO, NOTICE, WARNING, ERROR, CRITICAL, FATAL)
- Background cleanup operations
- Complete test suite
- Installation and deployment scripts
- Migration tools from v1.0

### Changed
- Restructured log directory layout (current/archive separation)
- Improved error handling and validation
- Performance optimizations for concurrent writes

### Fixed
- Concurrent write race conditions
- Permission handling issues
- Date-based log file naming

## [1.0.0] - 2025-01-01

### Added
- Initial release
- Basic text logging
- 3 log levels (INFO, WARNING, ERROR)
- Simple directory structure