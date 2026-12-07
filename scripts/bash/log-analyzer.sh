#!/usr/bin/env bash

# ==========================================================
# Log Analyzer Tool
# Purpose:
#   Analyze Linux logs for operational events and recurring messages.
# Jira: DEVOPS-012 (Parent: DEVOPS-011)
# Usage: ./scripts/bash/log-analyzer.sh <log-file> [search-pattern]
# ==========================================================

set -euo pipefail

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m'

# Disable ANSI colors when output is redirected or NO_COLOR is set.
if [[ ! -t 1 || -n "${NO_COLOR:-}" ]]; then
    RED='' GREEN='' YELLOW='' BLUE='' NC=''
fi

# Configuration variables
LOG_FILE=""
SEARCH_PATTERN=""
TOP_MESSAGES_LIMIT=10
RECENT_EVENTS_LIMIT=10

TOTAL_LINES=0
ERROR_COUNT=0
WARNING_COUNT=0
FAILURE_COUNT=0

# Pattern definitions (case-insensitive line matching)
ERROR_PATTERN='error'
WARNING_PATTERN='warn(ing)?'
FAILURE_PATTERN='fail(ed|ure|ing)?|denied|permission denied|unauthorized'
RELEVANT_PATTERN='error|warn(ing)?|fail(ed|ure|ing)?|denied|permission denied|unauthorized'

# Functions

show_help() {
    printf 'Usage: %s <log-file> [search-pattern]\n' "$0"
    printf '       %s -h|--help\n' "$0"
    printf '\nAnalyze Linux text log files in read-only mode and generate an operational report.\n'
    printf '\nExit Codes:\n'
    printf '  0  Success\n'
    printf '  1  Unexpected processing or execution failure\n'
    printf '  2  Invalid arguments, missing file, non-regular file, unreadable file, or empty file\n'
    printf '\nExample:\n  %s tests/logs/sample.log "timeout|connection refused"\n' "$0"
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
}

validate_log_file() {
    if [[ -z "${LOG_FILE:-}" ]]; then
        printf '%b[ERROR] Log file path is empty.%b\n' "$RED" "$NC" >&2
        return 2
    fi

    if [[ ! -f "$LOG_FILE" ]]; then
        if [[ -d "$LOG_FILE" ]]; then
            printf '%b[ERROR] Path is a directory, not a regular file: %s%b\n' "$RED" "$LOG_FILE" "$NC" >&2
        elif [[ -L "$LOG_FILE" ]]; then
            printf '%b[ERROR] Log file is a broken symbolic link: %s%b\n' "$RED" "$LOG_FILE" "$NC" >&2
        else
            printf '%b[ERROR] Log file does not exist or is not a regular file: %s%b\n' "$RED" "$LOG_FILE" "$NC" >&2
        fi
        return 2
    fi

    if [[ ! -r "$LOG_FILE" ]]; then
        printf '%b[ERROR] Log file is not readable: %s%b\n' "$RED" "$LOG_FILE" "$NC" >&2
        return 2
    fi

    if [[ ! -s "$LOG_FILE" ]]; then
        printf '%b[ERROR] Log file is empty: %s%b\n' "$RED" "$LOG_FILE" "$NC" >&2
        return 2
    fi

    return 0
}

display_file_information() {
    local line_count byte_count

    line_count="$(wc -l < "$LOG_FILE")" || return 1
    byte_count="$(wc -c < "$LOG_FILE")" || return 1

    printf '%b--- Log File Information ---%b\n' "$BLUE" "$NC"
    printf 'Path:       %s\n' "$LOG_FILE"
    printf 'Size:       %s bytes\n' "$byte_count"
    printf 'Line Count: %s\n\n' "$line_count"
}

count_matching_lines() {
    local pattern="$1"
    local count

    count="$(grep -ciE "$pattern" "$LOG_FILE")" || count=0
    printf '%s\n' "$count"
}

analyze_errors() {
    TOTAL_LINES="$(wc -l < "$LOG_FILE")" || return 1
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
    printf 'Failed / Denied Entries: %s\n\n' "$FAILURE_COUNT"
}

analyze_custom_pattern() {
    printf '%b--- Custom Pattern Analysis: %s ---%b\n' "$BLUE" "$SEARCH_PATTERN" "$NC"

    local matches match_count ranked
    matches="$(grep -iE -- "$SEARCH_PATTERN" "$LOG_FILE")" || matches=""

    if [[ -z "$matches" ]]; then
        printf 'Custom Pattern Matches:  0\n'
        printf 'No lines matched pattern: %s\n\n' "$SEARCH_PATTERN"
        return 0
    fi

    match_count="$(printf '%s\n' "$matches" | wc -l | awk '{print $1}')" || return 1
    ranked="$(
        printf '%s\n' "$matches" \
            | awk '{$1=$1; if (length($0) > 0) print}' \
            | sort \
            | uniq -c \
            | sort -nr \
            | head -n "$TOP_MESSAGES_LIMIT"
    )" || return 1

    printf 'Custom Pattern Matches:  %s\n' "$match_count"
    printf 'Top Matching Lines:\n%s\n\n' "$ranked"
}

identify_frequent_messages() {
    printf '%b--- Frequently Occurring Relevant Messages (Top %s) ---%b\n' "$BLUE" "$TOP_MESSAGES_LIMIT" "$NC"

    local ranked
    ranked="$(
        grep -iE "$RELEVANT_PATTERN" "$LOG_FILE" \
            | sed -E 's/^[A-Z][a-z]{2}[[:space:]]+[0-9]{1,2}[[:space:]]+[0-9]{2}:[0-9]{2}:[0-9]{2}(\.[0-9]+)?[[:space:]]+//' \
            | sed -E 's/^[0-9]{4}-[0-9]{2}-[0-9]{2}[T ][0-9]{2}:[0-9]{2}:[0-9]{2}(\.[0-9]+)?(Z|[+-][0-9]{2}:[0-9]{2})?[[:space:]]+//' \
            | sed -E 's/\[pid[[:space:]]*[0-9]+\]//gi; s/\[[0-9]+\]//g; s/pid=[0-9]+/pid=<id>/gi' \
            | awk '{$1=$1; if (length($0) > 0) print}' \
            | sort \
            | uniq -c \
            | sort -nr \
            | head -n "$TOP_MESSAGES_LIMIT"
    )" || true

    if [[ -z "$ranked" ]]; then
        printf 'No recurring relevant messages found.\n\n'
        return 0
    fi

    printf '%s\n\n' "$ranked"
}

display_recent_events() {
    printf '%b--- Recent Relevant Events (Last %s) ---%b\n' "$BLUE" "$RECENT_EVENTS_LIMIT" "$NC"

    local recent
    recent="$(grep -iE "$RELEVANT_PATTERN" "$LOG_FILE" | tail -n "$RECENT_EVENTS_LIMIT")" || true

    if [[ -z "$recent" ]]; then
        printf 'No relevant error, warning, or failure events found.\n\n'
        return 0
    fi

    printf '%s\n\n' "$recent"
}

print_summary() {
    local relevant_total severity

    relevant_total=$((ERROR_COUNT + WARNING_COUNT + FAILURE_COUNT))

    if (( ERROR_COUNT > 0 || FAILURE_COUNT > 0 )); then
        severity="${RED}Action recommended: errors or failed/denied operations were detected.${NC}"
    elif (( WARNING_COUNT > 0 )); then
        severity="${YELLOW}Monitor: warnings were detected with no error or failure lines.${NC}"
    else
        severity="${GREEN}Healthy: no errors, warnings, or failed/denied lines detected.${NC}"
    fi

    printf '%b--- Overall Analysis Summary ---%b\n' "$BLUE" "$NC"
    printf 'Analyzed %s log entries across %s.\n' "$TOTAL_LINES" "$LOG_FILE"
    printf 'Matched %s error, %s warning, and %s failed/denied entries (%s category matches total; lines may overlap across categories).\n' \
        "$ERROR_COUNT" "$WARNING_COUNT" "$FAILURE_COUNT" "$relevant_total"
    printf 'Status: %b\n' "$severity"
}

main() {
    local rc=0

    parse_arguments "$@"
    rc=$?
    if (( rc != 0 )); then
        return "$rc"
    fi

    validate_log_file
    rc=$?
    if (( rc != 0 )); then
        return "$rc"
    fi

    printf '%b========================================%b\n' "$BLUE" "$NC"
    printf '%b          Linux Log Analyzer            %b\n' "$BLUE" "$NC"
    printf '%b========================================%b\n' "$BLUE" "$NC"
    printf 'Log File: %s\n\n' "$LOG_FILE"

    display_file_information || return 1
    analyze_errors || return 1
    analyze_warnings || return 1
    analyze_failures || return 1

    if [[ -n "$SEARCH_PATTERN" ]]; then
        analyze_custom_pattern || return 1
    fi

    identify_frequent_messages || return 1
    display_recent_events || return 1
    print_summary || return 1

    return 0
}

main "$@"

