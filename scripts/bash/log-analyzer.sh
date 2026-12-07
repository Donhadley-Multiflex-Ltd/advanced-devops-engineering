#!/usr/bin/env bash

# ==========================================================
# Log Analyzer Tool
# Purpose:
#   Analyze Linux logs for operational events and recurring messages.
# Jira: DEVOPS-012-F (Parent: DEVOPS-012)
# Usage: ./scripts/bash/log-analyzer.sh <log-file> [search-pattern]
# ==========================================================

set -euo pipefail

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m'

if [[ ! -t 1 || -n "${NO_COLOR:-}" ]]; then
    RED='' GREEN='' YELLOW='' BLUE='' NC=''
fi

LOG_FILE=""
SEARCH_PATTERN=""
TOP_MESSAGES_LIMIT=10
RECENT_EVENTS_LIMIT=10

TOTAL_LINES=0
ERROR_COUNT=0
WARNING_COUNT=0
FAILURE_COUNT=0
RELEVANT_COUNT=0

# Count matching lines, not occurrences of individual words.
ERROR_PATTERN='error'
WARNING_PATTERN='warn(ing)?'
FAILURE_PATTERN='fail(ed|ure|ing)?|denied|permission denied|unauthorized'
RELEVANT_PATTERN="$ERROR_PATTERN|$WARNING_PATTERN|$FAILURE_PATTERN"

show_help() {
    printf 'Usage: %s <log-file> [search-pattern]\n' "$0"
    printf '       %s -h|--help\n' "$0"
    printf '\nAnalyze Linux text log files in read-only mode.\n'
    printf 'Default categories use case-insensitive whole-word matching.\n'
    printf 'Optional search-pattern is a case-insensitive, single-line literal string (not a regex).\n'
    printf 'An omitted or empty search-pattern runs default analysis only.\n'
    printf 'Empty readable files are valid. One log entry is one input line.\n'
    printf '\nExit Codes:\n'
    printf '  0  Successful validation and analysis (including no matches)\n'
    printf '  1  Processing or execution failure\n'
    printf '  2  Invalid arguments, missing file, non-regular file, or unreadable file\n'
    printf '\nExamples:\n  %s tests/logs/sample.log\n' "$0"
    printf '  %s tests/logs/sample.log "database"\n' "$0"
    printf '  %s tests/logs/sample.log "access denied"\n' "$0"
}

parse_arguments() {
    if [[ $# -eq 1 && ( "$1" == '-h' || "$1" == '--help' ) ]]; then
        show_help
        exit 0
    fi

    if [[ -z "${1:-}" ]]; then
        printf '%b[ERROR] A log file argument is required.%b\n' "$RED" "$NC" >&2
        show_help >&2
        return 2
    fi

    if [[ "$1" == -* ]]; then
        printf '%b[ERROR] Unsupported option: %s%b\n' "$RED" "$1" "$NC" >&2
        show_help >&2
        return 2
    fi

    if [[ $# -gt 2 ]]; then
        printf '%b[ERROR] Expected at most two arguments: <log-file> [search-pattern].%b\n' "$RED" "$NC" >&2
        show_help >&2
        return 2
    fi

    LOG_FILE="$1"
    SEARCH_PATTERN="${2:-}"
    if [[ "$SEARCH_PATTERN" == *$'\n'* ]]; then
        printf '[ERROR] Custom search pattern must be a single line.\n' >&2
        return 2
    fi
}

validate_log_file() {
    if [[ -z "$LOG_FILE" ]]; then
        printf '[ERROR] Log file path is empty.\n' >&2
        return 2
    fi

    if [[ ! -e "$LOG_FILE" ]]; then
        if [[ -L "$LOG_FILE" ]]; then
            printf '[ERROR] Symbolic link target does not exist or cannot be accessed: %s\n' "$LOG_FILE" >&2
        else
            printf '[ERROR] Log file does not exist or cannot be accessed: %s\n' "$LOG_FILE" >&2
        fi
        return 2
    fi

    if [[ ! -f "$LOG_FILE" ]]; then
        printf '[ERROR] Path is not a regular file: %s\n' "$LOG_FILE" >&2
        return 2
    fi

    if [[ ! -r "$LOG_FILE" ]]; then
        printf '[ERROR] Log file is not readable: %s\n' "$LOG_FILE" >&2
        return 2
    fi

    if [[ ! -s "$LOG_FILE" ]]; then
        printf '%b[INFO] Log file is empty.%b\n' "$BLUE" "$NC"
    fi

    return 0
}

# Normalize only grep's documented no-match status (1) to success.
# Any other grep failure must propagate as a processing error.
# Options are supplied by our own functions, not directly by the user.
grep_checked() {
    local rc
    if grep "$@"; then
        return 0
    else
        rc=$?
    fi

    if (( rc == 1 )); then
        return 0
    fi

    printf '[ERROR] grep failed while processing %s (exit %s).\n' "$LOG_FILE" "$rc" >&2
    return 1
}

count_matching_lines() {
    local pattern="$1"
    local count

    # grep -c prints 0 even when its exit status is 1 (no matches).
    count="$(grep_checked -aEiwc -- "$pattern" "$LOG_FILE")" || return 1
    if [[ ! "$count" =~ ^[0-9]+$ ]]; then
        printf '[ERROR] Invalid count returned for pattern: %s\n' "$pattern" >&2
        return 1
    fi
    printf '%s\n' "$count"
}

display_file_information() {
    local byte_count

    # awk counts the final record even when it has no trailing newline.
    TOTAL_LINES="$(awk 'END {print NR+0}' < "$LOG_FILE")" || return 1
    byte_count="$(wc -c < "$LOG_FILE")" || return 1

    printf '%b--- Log File Information ---%b\n' "$BLUE" "$NC"
    printf 'Path:       %s\n' "$LOG_FILE"
    printf 'Size:       %s bytes\n' "$byte_count"
    printf 'Line Count: %s\n\n' "$TOTAL_LINES"
}

analyze_errors() {
    ERROR_COUNT="$(count_matching_lines "$ERROR_PATTERN")" || return 1

    printf '%b--- Entry Counts ---%b\n' "$BLUE" "$NC"
    printf 'Total Log Entries:       %s\n' "$TOTAL_LINES"
    printf '%bError Entries:           %s%b\n' "$RED" "$ERROR_COUNT" "$NC"
}

analyze_warnings() {
    WARNING_COUNT="$(count_matching_lines "$WARNING_PATTERN")" || return 1
    printf '%bWarning Entries:         %s%b\n' "$YELLOW" "$WARNING_COUNT" "$NC"
}

analyze_failures() {
    FAILURE_COUNT="$(count_matching_lines "$FAILURE_PATTERN")" || return 1
    RELEVANT_COUNT="$(count_matching_lines "$RELEVANT_PATTERN")" || return 1
    printf 'Failed / Denied Entries: %s\n' "$FAILURE_COUNT"
    printf 'Distinct Matching Lines: %s\n\n' "$RELEVANT_COUNT"
}

# Read the entire ranked stream to avoid SIGPIPE from head under pipefail.
rank_messages() {
    LC_ALL=C sort \
        | uniq -c \
        | LC_ALL=C sort -nr \
        | awk -v limit="$TOP_MESSAGES_LIMIT" 'NR <= limit'
}

# Use a temporary snapshot of the matching lines so the displayed count
# and output agree even if the original log changes between operations.
analyze_custom_pattern() (
    local matches_file match_count

    matches_file="$(mktemp)" || return 1
    trap 'rm -f -- "$matches_file"' EXIT

    grep_checked -aFi -- "$SEARCH_PATTERN" "$LOG_FILE" > "$matches_file" || return 1
    match_count="$(awk 'END {print NR+0}' < "$matches_file")" || return 1
    if [[ ! "$match_count" =~ ^[0-9]+$ ]]; then
        printf '[ERROR] Invalid custom-pattern count.\n' >&2
        return 1
    fi

    printf '%b===== Custom Pattern Analysis =====%b\n' "$BLUE" "$NC" || return 1
    printf 'Search Pattern: %s\n' "$SEARCH_PATTERN" || return 1
    printf 'Matching Entries: %s\n' "$match_count" || return 1

    if (( match_count == 0 )); then
        printf '[INFO] No entries match the supplied pattern.\n\n' || return 1
        return 0
    fi

    cat -- "$matches_file" || return 1
    printf '\n' || return 1
)

identify_frequent_messages() {
    printf '%b--- Frequently Occurring Relevant Messages (Top %s) ---%b\n' "$BLUE" "$TOP_MESSAGES_LIMIT" "$NC"

    local ranked
    # Preserve the existing timestamp/PID/whitespace normalization rules.
    ranked="$(
        grep_checked -aEiw -- "$RELEVANT_PATTERN" "$LOG_FILE" \
            | sed -E 's/^[A-Z][a-z]{2}[[:space:]]+[0-9]{1,2}[[:space:]]+[0-9]{2}:[0-9]{2}:[0-9]{2}(\.[0-9]+)?[[:space:]]+//' \
            | sed -E 's/^[0-9]{4}-[0-9]{2}-[0-9]{2}[T ][0-9]{2}:[0-9]{2}:[0-9]{2}(\.[0-9]+)?(Z|[+-][0-9]{2}:[0-9]{2})?[[:space:]]+//' \
            | sed -E 's/\[pid[[:space:]]*[0-9]+\]//gi; s/\[[0-9]+\]//g; s/pid=[0-9]+/pid=<id>/gi' \
            | awk '{$1=$1; if (length($0) > 0) print}' \
            | rank_messages
    )" || return 1

    if [[ -z "$ranked" ]]; then
        printf 'No recurring relevant messages found.\n\n'
        return 0
    fi

    printf '%s\n\n' "$ranked"
}

display_recent_events() {
    printf '%b--- Recent Relevant Events (Last %s) ---%b\n' "$BLUE" "$RECENT_EVENTS_LIMIT" "$NC"

    local recent
    recent="$(grep_checked -aEiw -- "$RELEVANT_PATTERN" "$LOG_FILE" | tail -n "$RECENT_EVENTS_LIMIT")" || return 1

    if [[ -z "$recent" ]]; then
        printf 'No relevant error, warning, or failure events found.\n\n'
        return 0
    fi

    printf '%s\n\n' "$recent"
}

print_summary() {
    local category_total severity
    category_total=$((ERROR_COUNT + WARNING_COUNT + FAILURE_COUNT))

    if (( ERROR_COUNT > 0 || FAILURE_COUNT > 0 )); then
        severity="${RED}Action recommended: errors or failed/denied operations were detected.${NC}"
    elif (( WARNING_COUNT > 0 )); then
        severity="${YELLOW}Monitor: warnings were detected with no error or failure lines.${NC}"
    else
        severity="${GREEN}No matching error, warning, or failure lines detected.${NC}"
    fi

    printf '%b--- Overall Analysis Summary ---%b\n' "$BLUE" "$NC"
    printf 'Analyzed %s log entries across %s.\n' "$TOTAL_LINES" "$LOG_FILE"
    printf 'Matched %s error, %s warning, and %s failed/denied entries.\n' \
        "$ERROR_COUNT" "$WARNING_COUNT" "$FAILURE_COUNT"
    printf 'Distinct matching lines: %s\n' "$RELEVANT_COUNT"
    printf 'Category matches total: %s (lines may overlap across categories).\n' "$category_total"
    printf 'Status: %b\n' "$severity"
}

processing_error() {
    printf '[ERROR] %s failed; analysis did not complete successfully.\n' "$1" >&2
}

main() {
    parse_arguments "$@" || return 2
    validate_log_file || return 2

    printf '%b========================================%b\n' "$BLUE" "$NC"
    printf '%b          Linux Log Analyzer            %b\n' "$BLUE" "$NC"
    printf '%b========================================%b\n' "$BLUE" "$NC"
    printf 'Log File: %s\n\n' "$LOG_FILE"

    display_file_information || { processing_error 'File information'; return 1; }
    analyze_errors || { processing_error 'Error counting'; return 1; }
    analyze_warnings || { processing_error 'Warning counting'; return 1; }
    analyze_failures || { processing_error 'Failure/relevant-line counting'; return 1; }

    if [[ -n "$SEARCH_PATTERN" ]]; then
        analyze_custom_pattern || { processing_error 'Custom pattern analysis'; return 1; }
    fi

    identify_frequent_messages || { processing_error 'Frequency analysis'; return 1; }
    display_recent_events || { processing_error 'Recent-event analysis'; return 1; }
    print_summary || { processing_error 'Summary reporting'; return 1; }

    return 0
}

main "$@"

