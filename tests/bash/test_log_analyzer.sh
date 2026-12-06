#!/usr/bin/env bash

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCRIPT="$REPO_ROOT/scripts/bash/log-analyzer.sh"
SAMPLE_LOG="$REPO_ROOT/tests/logs/sample.log"

TMP_DIR="$(mktemp -d)"
cleanup() {
    # Restore permissions if needed so rm -rf succeeds cleanly.
    chmod -R u+rwx "$TMP_DIR" 2>/dev/null || true
    rm -rf "$TMP_DIR"
}
trap cleanup EXIT

PASS_COUNT=0
FAIL_COUNT=0

assert_eq() {
    local actual="$1"
    local expected="$2"
    local message="$3"

    if [[ "$actual" == "$expected" ]]; then
        PASS_COUNT=$((PASS_COUNT + 1))
    else
        FAIL_COUNT=$((FAIL_COUNT + 1))
        printf '[FAIL] %s (expected: %q, actual: %q)\n' "$message" "$expected" "$actual" >&2
    fi
}

assert_contains() {
    local haystack="$1"
    local needle="$2"
    local message="$3"

    if [[ "$haystack" == *"$needle"* ]]; then
        PASS_COUNT=$((PASS_COUNT + 1))
    else
        FAIL_COUNT=$((FAIL_COUNT + 1))
        printf '[FAIL] %s (missing substring: %q)\n' "$message" "$needle" >&2
    fi
}

run_cmd() {
    local stdout_file="$TMP_DIR/stdout.txt"
    local stderr_file="$TMP_DIR/stderr.txt"
    local rc=0

    : > "$stdout_file"
    : > "$stderr_file"

    if "$@" >"$stdout_file" 2>"$stderr_file"; then
        rc=0
    else
        rc=$?
    fi

    LAST_RC="$rc"
    LAST_OUT="$(cat "$stdout_file")"
    LAST_ERR="$(cat "$stderr_file")"
}

# 1. Syntax check
run_cmd bash -n "$SCRIPT"
assert_eq "$LAST_RC" "0" "Bash syntax check passes"

# 2. Help output and exit code 0
run_cmd "$SCRIPT" --help
assert_eq "$LAST_RC" "0" "--help exits with code 0"
assert_contains "$LAST_OUT" "Usage:" "--help prints usage"

# 3. Argument and file validation failures (exit code 2, errors on stderr)
run_cmd "$SCRIPT"
assert_eq "$LAST_RC" "2" "Missing argument exits with code 2"
assert_contains "$LAST_ERR" "[ERROR]" "Missing argument writes error to stderr"

run_cmd "$SCRIPT" ""
assert_eq "$LAST_RC" "2" "Empty string argument exits with code 2"
assert_contains "$LAST_ERR" "[ERROR]" "Empty argument writes error to stderr"

run_cmd "$SCRIPT" "$TMP_DIR/does-not-exist.log"
assert_eq "$LAST_RC" "2" "Non-existent file exits with code 2"
assert_contains "$LAST_ERR" "[ERROR]" "Non-existent file writes error to stderr"

mkdir -p "$TMP_DIR/a_directory"
run_cmd "$SCRIPT" "$TMP_DIR/a_directory"
assert_eq "$LAST_RC" "2" "Directory path exits with code 2"
assert_contains "$LAST_ERR" "[ERROR]" "Directory path writes error to stderr"

: > "$TMP_DIR/empty.log"
run_cmd "$SCRIPT" "$TMP_DIR/empty.log"
assert_eq "$LAST_RC" "2" "Empty file exits with code 2"
assert_contains "$LAST_ERR" "[ERROR]" "Empty file writes error to stderr"

ln -s "$TMP_DIR/missing-target.log" "$TMP_DIR/broken.log"
run_cmd "$SCRIPT" "$TMP_DIR/broken.log"
assert_eq "$LAST_RC" "2" "Broken symlink exits with code 2"
assert_contains "$LAST_ERR" "[ERROR]" "Broken symlink writes error to stderr"

UNREADABLE_FILE="$TMP_DIR/unreadable.log"
printf 'INFO test entry\n' > "$UNREADABLE_FILE"
chmod 000 "$UNREADABLE_FILE"
if [[ ! -r "$UNREADABLE_FILE" ]]; then
    run_cmd "$SCRIPT" "$UNREADABLE_FILE"
    assert_eq "$LAST_RC" "2" "Unreadable file exits with code 2"
    assert_contains "$LAST_ERR" "[ERROR]" "Unreadable file writes error to stderr"
fi

# 4. Controlled sample log validation + immutability check
BEFORE_HASH="$(sha256sum "$SAMPLE_LOG" | awk '{print $1}')"
run_cmd "$SCRIPT" "$SAMPLE_LOG"
AFTER_HASH="$(sha256sum "$SAMPLE_LOG" | awk '{print $1}')"

assert_eq "$LAST_RC" "0" "Sample log analysis exits with code 0"
assert_eq "$BEFORE_HASH" "$AFTER_HASH" "Sample log file remains unchanged after analysis"
assert_contains "$LAST_OUT" "Total Log Entries:       10" "Sample log total entries is 10"
assert_contains "$LAST_OUT" "Error Entries:           4" "Sample log error entries is 4"
assert_contains "$LAST_OUT" "Warning Entries:         2" "Sample log warning entries is 2"
assert_contains "$LAST_OUT" "Failed / Denied Entries: 3" "Sample log failed/denied entries is 3"
assert_contains "$LAST_OUT" "2 ERROR Database connection unavailable" "Top recurring message is reported"

# 5. Custom search pattern
run_cmd "$SCRIPT" "$SAMPLE_LOG" "database"
assert_eq "$LAST_RC" "0" "Custom search 'database' exits with code 0"
assert_contains "$LAST_OUT" "Custom Pattern Matches:  2" "Custom search 'database' matches 2 lines"

run_cmd "$SCRIPT" "$SAMPLE_LOG" "access denied"
assert_eq "$LAST_RC" "0" "Custom search 'access denied' exits with code 0"
assert_contains "$LAST_OUT" "Custom Pattern Matches:  1" "Custom search 'access denied' matches 1 line"

# 6. Path with spaces
SPACE_LOG="$TMP_DIR/folder with spaces/my sample log.log"
mkdir -p "$(dirname "$SPACE_LOG")"
cp "$SAMPLE_LOG" "$SPACE_LOG"
run_cmd "$SCRIPT" "$SPACE_LOG"
assert_eq "$LAST_RC" "0" "File path with spaces succeeds with exit code 0"
assert_contains "$LAST_OUT" "Total Log Entries:       10" "File path with spaces reports 10 entries"

printf 'Passed: %d, Failed: %d\n' "$PASS_COUNT" "$FAIL_COUNT"
if (( FAIL_COUNT > 0 )); then
    exit 1
fi