# Log Analyzer Guide

## 1. Purpose and Functionality

`scripts/bash/log-analyzer.sh` is a **read-only Bash tool** for analysing Linux text log files during incident triage and root-cause investigation.

It inspects a log file without modifying it and generates a structured report containing:

- Log file metadata (path, byte size, and line count).
- Entry counts (total lines, errors, warnings, and failed/denied operations).
- Optional custom pattern match counts and top matching lines.
- Top recurring relevant messages ranked by frequency.
- Most recent relevant log events.
- Overall analysis summary and severity status.

## 2. Prerequisites and Required Utilities

### Runtime Environment

- Bash 4+ (`#!/usr/bin/env bash`) on Linux or a Unix-like environment.
- `set -euo pipefail` enabled for strict error handling.
- Read permissions on the target log files.

### Required Linux Utilities

| Utility | Purpose                                                   |
| ------- | --------------------------------------------------------- |
| `bash`  | Execute the script and perform syntax checks (`bash -n`). |
| `wc`    | Count lines and bytes (`wc -l`, `wc -c`).                 |
| `grep`  | Search and count matching patterns.                       |
| `awk`   | Process and extract matching log entries.                 |
| `sed`   | Normalise log messages.                                   |
| `sort`  | Sort matching entries.                                    |
| `uniq`  | Count recurring messages (`uniq -c`).                     |
| `tail`  | Retrieve the most recent entries.                         |
| `head`  | Limit displayed results.                                  |

### Optional Environment Variables

- `NO_COLOR`: Set to any non-empty value (e.g. `NO_COLOR=1`) to disable ANSI colour codes.
- Colours are automatically disabled when standard output is not a terminal (`[[ ! -t 1 ]]`).

## 3. Location and Execution Permissions

| Component             | Location                       |
| --------------------- | ------------------------------ |
| Main script           | `scripts/bash/log-analyzer.sh` |
| Sample test fixture   | `tests/logs/sample.log`        |
| Automated test script | `tests/test_log_analyzer.sh`   |

Make the scripts executable from the repository root:

```bash
chmod +x scripts/bash/log-analyzer.sh tests/test_log_analyzer.sh
```

## 4. Command-Line Arguments

### Usage

```bash
# Default analysis
./scripts/bash/log-analyzer.sh <log-file>

# Analysis with custom search pattern
./scripts/bash/log-analyzer.sh <log-file> [search-pattern]

# Display help
./scripts/bash/log-analyzer.sh -h|--help
```

### Arguments

- `<log-file>` (required): Path to a non-empty, readable regular log file. Paths containing spaces are supported when quoted.
- `[search-pattern]` (optional): Extended regular expression (`grep -iE`) for case-insensitive custom line matching and frequency ranking.
- `-h, --help`: Displays usage information and exit codes, then exits with status `0`.

## 5. Default Analysis Behaviour

### Case-Insensitive Matching

The script identifies:

- Errors
- Warnings
- Failures and denied operations

Matching is case-insensitive and counts matching **lines**, not individual keyword occurrences.

### Overlapping Categories

Each category (`ERROR_PATTERN`, `WARNING_PATTERN`, `FAILURE_PATTERN`) is evaluated independently.

A single log line can match multiple categories and will be counted in each matching category.

### Frequency Normalisation

`identify_frequent_messages`:

1. Filters relevant log entries.
2. Removes common syslog/ISO timestamps and bracketed or key-value PIDs.
3. Normalises whitespace.
4. Counts identical normalised messages using:

```bash
sort | uniq -c | sort -nr
```

5. Displays the top `TOP_MESSAGES_LIMIT` entries (default: `10`).

### Recent Events

`display_recent_events` displays the last `RECENT_EVENTS_LIMIT` matching lines (default: `10`) in their original file order.

### Read-Only Guarantee

The source log file is never written to or modified.

## 6. Optional Custom Search

When a second argument (`SEARCH_PATTERN`) is provided:

- `analyze_custom_pattern` searches the log file using:

```bash
grep -iE -- "$SEARCH_PATTERN"
```

- If no lines match, the script reports `0` matches without failing.
- If matches are found, it displays:
  - Total matching line count.
  - Top matching lines ranked by frequency.

Frequency ranking uses:

```bash
awk
sort
uniq -c
sort -nr
head
```

## 7. Example Commands and Expected Output

### Default Run on Controlled Sample Log

```bash
./scripts/bash/log-analyzer.sh tests/logs/sample.log

echo $?
```

Expected counts and key report sections for `tests/logs/sample.log`:

```text
========================================
          Linux Log Analyzer
========================================

Log File: tests/logs/sample.log

--- Log File Information ---
Path:       tests/logs/sample.log
Size:       ... bytes
Line Count: 10

--- Entry Counts ---
Total Log Entries:       10
Error Entries:           4
Warning Entries:         2
Failed / Denied Entries: 3

--- Frequently Occurring Relevant Messages (Top 10) ---
      2 ERROR Database connection unavailable
...

--- Recent Relevant Events (Last 10) ---
...

--- Overall Analysis Summary ---
Analyzed 10 log entries across tests/logs/sample.log.

Matched 4 error, 2 warning, and 3 failed/denied entries
(9 category matches total; lines may overlap across categories).

Status: Action recommended: errors or failed/denied operations were detected.
```

Expected exit code:

```text
0
```

### Custom Search Example

Search for database-related entries:

```bash
./scripts/bash/log-analyzer.sh tests/logs/sample.log "database"

echo $?
```

Expected output includes:

```text
Custom Pattern Matches: 2
```

Expected exit code:

```text
0
```

## 8. Exit Codes

| Exit Code | Meaning                                 | Typical Causes                                                                                                                |
| --------- | --------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------- |
| `0`       | Success                                 | Analysis completed or help displayed.                                                                                         |
| `1`       | Execution / processing error            | Internal command failure during report generation.                                                                            |
| `2`       | Invalid input / file validation failure | Missing arguments, extra arguments, unknown options, missing file, directory, broken symlink, unreadable file, or empty file. |

## 9. Manual Validation Procedures

### 9.1 Syntax Check

Check the script for Bash syntax errors:

```bash
bash -n scripts/bash/log-analyzer.sh
```

### 9.2 Help Flag Check

```bash
./scripts/bash/log-analyzer.sh --help

printf 'Exit: %s\n' "$?"
```

Expected exit code: `0`.

### 9.3 Negative Validation Checks

The following tests should return exit code `2` and display an `[ERROR]` message on stderr.

```bash
./scripts/bash/log-analyzer.sh

./scripts/bash/log-analyzer.sh ""

./scripts/bash/log-analyzer.sh /tmp

./scripts/bash/log-analyzer.sh /nonexistent/path/app.log
```

### 9.4 File Paths with Spaces and Immutability Check

Test that the script handles paths containing spaces and does not modify the source log file.

```bash
# Create test directory
mkdir -p "/tmp/log test dir"

# Copy sample log
cp tests/logs/sample.log "/tmp/log test dir/app service.log"

# Record original checksum
sha256sum "/tmp/log test dir/app service.log"

# Run analyzer
./scripts/bash/log-analyzer.sh "/tmp/log test dir/app service.log"

# Verify checksum remains unchanged
sha256sum "/tmp/log test dir/app service.log"

# Clean up
rm -rf "/tmp/log test dir"
```

The checksums before and after execution should match.

## 10. Automated Test Execution

Run the automated test suite from the repository root:

```bash
./tests/test_log_analyzer.sh
```

The test suite verifies:

- Bash syntax (`bash -n`).
- Help flag functionality.
- Exit code `2` for invalid inputs.
- Sample log entry counts.
- Frequency ranking output.
- Custom search patterns.
- File paths containing spaces.
- Source log file checksum immutability.

## 11. Basic Troubleshooting

| Problem                                       | Possible Cause / Solution                                                                                                              |
| --------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------- |
| Exit code `2` on a real log file              | Check permissions using `ls -l` and verify the file exists and is non-empty using `[[ -s file ]]`.                                     |
| Permission denied                             | You may need elevated permissions (`sudo`) or membership of a log-reading group such as `adm`.                                         |
| Exit code `2` on a symlink                    | Broken symlinks are intentionally rejected (`[[ ! -f ]]`). Ensure the target exists and is a readable regular file.                    |
| Unexpectedly high or low counts               | Counts represent matching lines, not individual words. Categories can overlap.                                                         |
| Unexpected error matches                      | `ERROR_PATTERN` matches the substring `error` case-insensitively. For example, `errorfree` also matches unless the pattern is refined. |
| Garbled escape sequences in redirected output | Set `NO_COLOR=1` to disable ANSI colour codes.                                                                                         |

## 12. Known Limitations and Security Considerations

### Line-Oriented Text Processing

The script is designed for text-based log files.

It reads full matching sets into shell variables (`matches`, `ranked`, `recent`).

Very large log files or extremely long lines may increase memory consumption and execution time.

### Regex Pattern Behaviour

`SEARCH_PATTERN` is passed directly to `grep -iE`.

Avoid untrusted user-supplied regular expressions in automated pipelines if regex denial-of-service or unintended pattern behaviour is a concern.

### Sensitive Data in Logs

Log files may contain sensitive information, including:

- IP addresses.
- Usernames.
- Authentication tokens.
- Stack traces.
- Customer or application data.

Treat analyzer output and test fixtures with the same care as the original log files.

**Never commit real production credentials or sensitive customer data to version control.**

### Unprivileged vs Root Execution

Running as root can bypass standard Unix permission restrictions.

This can affect permission-denial test cases because `[[ -r ]]` may still evaluate to true when executed as root.

For reliable permission testing, use an unprivileged account.
