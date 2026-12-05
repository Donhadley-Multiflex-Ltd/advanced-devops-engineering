#!/usr/bin/env bash
# Server Health Check | DEVOPS-011-E
# Read-only Linux health checks. Run with --help for the CLI contract.
# Health exit codes: 0 healthy, 1 warning, 2 critical.
# Tool exit codes: 3 invalid configuration, 4 execution/collection error.

# Expected non-zero command statuses are handled explicitly.
set -uo pipefail
export LC_ALL=C

CPU_LOAD_PASS_THRESHOLD="${CPU_LOAD_PASS_THRESHOLD:-0.7}"
CPU_LOAD_WARNING_THRESHOLD="${CPU_LOAD_WARNING_THRESHOLD:-1.0}"
MEMORY_PASS_THRESHOLD="${MEMORY_PASS_THRESHOLD:-80}"
MEMORY_WARNING_THRESHOLD="${MEMORY_WARNING_THRESHOLD:-90}"
DISK_PASS_THRESHOLD="${DISK_PASS_THRESHOLD:-80}"
DISK_WARNING_THRESHOLD="${DISK_WARNING_THRESHOLD:-90}"
SERVICE_NAME="${SERVICE_NAME:-nginx}"
TEST_URL="${TEST_URL:-https://github.com}"
CURL_TIMEOUT="${CURL_TIMEOUT:-5}"

OVERALL_EXIT=0
PASS_COUNT=0
WARN_COUNT=0
FAIL_COUNT=0
EXECUTION_ERRORS=0
RED='' GREEN='' YELLOW='' NC=''
if [[ -t 1 && ! -v NO_COLOR && ${TERM:-dumb} != dumb ]]; then
    RED=$'\033[0;31m' GREEN=$'\033[0;32m' YELLOW=$'\033[1;33m' NC=$'\033[0m'
fi

usage() {
    printf '%s\n' 'Usage: server-health-check.sh [OPTIONS]' '' \
        'Options (built-in defaults; environment variables may override):' \
        '  --service NAME                 Systemd service (nginx)' \
        '  --url URL                      HTTP(S) endpoint (https://github.com)' \
        '  --timeout SECONDS              Positive curl timeout (5)' \
        '  --cpu-pass-threshold N         Load per CPU: warning starts at N (0.7)' \
        '  --cpu-warning-threshold N      Load per CPU: critical starts at N (1.0)' \
        '  --memory-pass-threshold N      Memory: warning starts at N% (80)' \
        '  --memory-warning-threshold N   Memory: critical starts at N% (90)' \
        '  --disk-pass-threshold N        Disk: warning starts at N% (80)' \
        '  --disk-warning-threshold N     Disk: critical starts at N% (90)' \
        '  --disk-threshold N             Alias for --disk-pass-threshold' \
        '  --cpu-critical-threshold N     Alias for --cpu-warning-threshold' \
        '  --memory-critical-threshold N  Alias for --memory-warning-threshold' \
        '  --disk-critical-threshold N    Alias for --disk-warning-threshold' \
        '  --no-color                     Disable ANSI colors' \
        '  -h, --help                     Display help and exit 0' '' \
        'Thresholds: below lower = PASS; lower to below upper = WARN;' \
        'at or above upper = FAIL. Lower must be strictly below upper.' \
        'Configuration precedence: CLI > environment > defaults.' \
        'Exit codes: 0 HEALTHY, 1 WARNING, 2 CRITICAL, 3 invalid input,' \
        '            4 execution error (health cannot be fully determined).'
}

config_error() {
    printf '[ERROR] %s\n' "$1" >&2
    exit 3
}

is_number() {
    [[ $1 =~ ^[0-9]+([.][0-9]+)?$ && ${#1} -le 18 ]]
}

parse_args() {
    while (( $# > 0 )); do
        case "$1" in
            -h|--help) usage; exit 0 ;;
            --no-color) RED='' GREEN='' YELLOW='' NC=''; shift; continue ;;
            --service|--url|--timeout|--cpu-pass-threshold|--cpu-warning-threshold|--cpu-critical-threshold|--memory-pass-threshold|--memory-warning-threshold|--memory-critical-threshold|--disk-threshold|--disk-pass-threshold|--disk-warning-threshold|--disk-critical-threshold)
                [[ $# -ge 2 && -n ${2:-} && ${2:-} != -* ]] || config_error "$1 requires a valid value."
                ;;
            *) config_error "Unknown option: $1. Use --help." ;;
        esac
        case "$1" in
            --service) SERVICE_NAME="$2" ;;
            --url) TEST_URL="$2" ;;
            --timeout) CURL_TIMEOUT="$2" ;;
            --cpu-pass-threshold) CPU_LOAD_PASS_THRESHOLD="$2" ;;
            --cpu-warning-threshold|--cpu-critical-threshold) CPU_LOAD_WARNING_THRESHOLD="$2" ;;
            --memory-pass-threshold) MEMORY_PASS_THRESHOLD="$2" ;;
            --memory-warning-threshold|--memory-critical-threshold) MEMORY_WARNING_THRESHOLD="$2" ;;
            --disk-threshold|--disk-pass-threshold) DISK_PASS_THRESHOLD="$2" ;;
            --disk-warning-threshold|--disk-critical-threshold) DISK_WARNING_THRESHOLD="$2" ;;
        esac
        shift 2
    done
}

record_status() {
    local status="$1" message="$2" color=''
    case "$status" in
        PASS) PASS_COUNT=$((PASS_COUNT + 1)); color="$GREEN" ;;
        WARN) WARN_COUNT=$((WARN_COUNT + 1)); color="$YELLOW"
              if (( OVERALL_EXIT < 1 )); then OVERALL_EXIT=1; fi ;;
        FAIL) FAIL_COUNT=$((FAIL_COUNT + 1)); color="$RED"; OVERALL_EXIT=2 ;;
        *) printf '[ERROR] Invalid internal status: %s\n' "$status" >&2; return 1 ;;
    esac
    printf '%s[%s]%s %s\n' "$color" "$status" "$NC" "$message"
}

processing_error() {
    EXECUTION_ERRORS=$((EXECUTION_ERRORS + 1))
    printf '[ERROR] %s\n' "$1" >&2
    record_status FAIL "Check could not be completed: $1"
}

# awk supports decimal comparisons and avoids a separate bc dependency.
validate_pair() {
    local name="$1" lower="$2" upper="$3" kind="$4" rc=0
    is_number "$lower" && is_number "$upper" || config_error "$name thresholds must be non-negative decimal numbers."
    awk -v lo="$lower" -v hi="$upper" -v kind="$kind" 'BEGIN {
        if (lo+0 < hi+0 && (kind != "percent" || hi+0 <= 100)) exit 0
        exit 1
    }' || rc=$?
    case "$rc" in
        0) ;;
        1) config_error "$name lower threshold must be less than the upper threshold (percentages: 0-100)." ;;
        *) processing_error "Unable to validate $name thresholds."; return 1 ;;
    esac
}

validate_config() {
    local rc=0
    [[ $SERVICE_NAME =~ ^[A-Za-z0-9_][A-Za-z0-9_.@:-]*$ ]] || config_error 'Invalid service name; supply a single systemd unit name.'
    [[ $TEST_URL =~ ^https?://[^/[:space:][:cntrl:]]+ && ! $TEST_URL =~ [[:space:][:cntrl:]] ]] || config_error 'TEST_URL must be an HTTP(S) URL without spaces or control characters.'
    is_number "$CURL_TIMEOUT" || config_error 'Timeout must be a positive decimal number.'
    awk -v t="$CURL_TIMEOUT" 'BEGIN { exit !(t+0 > 0) }' || rc=$?
    case "$rc" in
        0) ;;
        1) config_error 'Timeout must be greater than zero.' ;;
        *) processing_error 'Unable to validate timeout.'; return 1 ;;
    esac
    validate_pair CPU "$CPU_LOAD_PASS_THRESHOLD" "$CPU_LOAD_WARNING_THRESHOLD" load || return 1
    validate_pair Memory "$MEMORY_PASS_THRESHOLD" "$MEMORY_WARNING_THRESHOLD" percent || return 1
    validate_pair Disk "$DISK_PASS_THRESHOLD" "$DISK_WARNING_THRESHOLD" percent || return 1
}

# Hostname and uptime are informational, not severity inputs.
check_hostname() {
    local value
    if value=$(hostnamectl --static 2>/dev/null) && [[ -n $value ]]; then
        printf '[INFO] Hostname: %s\n' "$value"
    elif value=$(hostname 2>/dev/null) && [[ -n $value ]]; then
        printf '[INFO] Hostname: %s\n' "$value"
    else
        printf '[INFO] Hostname: unavailable\n'
    fi
}

check_uptime() {
    local value
    if value=$(uptime -p 2>/dev/null) && [[ -n $value ]]; then
        printf '[INFO] Uptime: %s\n' "$value"
    else
        printf '[INFO] Uptime: unavailable\n'
    fi
}

classify_numeric() {
    local value="$1" lower="$2" upper="$3" multiplier="${4:-1}"
    awk -v v="$value" -v lo="$lower" -v hi="$upper" -v m="$multiplier" 'BEGIN {
        if (v+0 < lo*m) print "PASS";
        else if (v+0 < hi*m) print "WARN";
        else print "FAIL";
    }'
}

report_numeric() {
    local value="$1" lower="$2" upper="$3" message="$4" multiplier="${5:-1}" status
    if ! status=$(classify_numeric "$value" "$lower" "$upper" "$multiplier") || [[ ! $status =~ ^(PASS|WARN|FAIL)$ ]]; then
        processing_error "Unable to classify $message"
        return 0
    fi
    record_status "$status" "$message"
}

check_cpu_load() {
    local cpu_count load_avg
    if ! cpu_count=$(nproc) || [[ ! $cpu_count =~ ^[1-9][0-9]*$ ]] ||
       ! load_avg=$(awk 'NR==1 {print $1}' /proc/loadavg) || ! is_number "$load_avg"; then
        processing_error 'Unable to collect CPU count or one-minute load average.'
        return 0
    fi
    report_numeric "$load_avg" "$CPU_LOAD_PASS_THRESHOLD" "$CPU_LOAD_WARNING_THRESHOLD" \
        "CPU Load: $load_avg across $cpu_count CPU(s)" "$cpu_count"
}

check_memory() {
    local metrics used total percentage status
    if ! metrics=$(awk -v lo="$MEMORY_PASS_THRESHOLD" -v hi="$MEMORY_WARNING_THRESHOLD" '
        /^(MemTotal|MemAvailable|MemFree|Buffers|Cached):/ {
            if ($2 !~ /^[0-9]+$/) { bad=1; next }
            key=$1; sub(/:$/, "", key); mem[key]=$2
        }
        END {
            if (bad || !("MemTotal" in mem) || mem["MemTotal"] <= 0) exit 1
            total=mem["MemTotal"]
            if ("MemAvailable" in mem) avail=mem["MemAvailable"]
            else if (("MemFree" in mem) && ("Buffers" in mem) && ("Cached" in mem))
                avail=mem["MemFree"]+mem["Buffers"]+mem["Cached"]
            else exit 1
            used=total-avail; if (used<0) used=0
            pct=100*used/total
            status=(pct < lo+0 ? "PASS" : (pct < hi+0 ? "WARN" : "FAIL"))
            printf "%.0f %.0f %.2f %s\n", used, total, pct, status
        }' /proc/meminfo); then
        processing_error 'Unable to collect memory metrics.'
        return 0
    fi
    if ! read -r used total percentage status <<< "$metrics" || ! is_number "$percentage" || [[ ! $status =~ ^(PASS|WARN|FAIL)$ ]]; then
        processing_error 'Invalid memory metrics.'
        return 0
    fi
    record_status "$status" "Memory Usage: $used/$total KiB ($percentage%)"
}

check_disk_usage() {
    local rows usage mount header found=0
    # GNU df: exclude memory-backed filesystems and read-only squashfs (e.g. snaps).
    # Capture df's status before reading rows; no hidden process-substitution failure.
    if ! rows=$(df --output=pcent,target -x tmpfs -x devtmpfs -x squashfs); then
        processing_error 'Unable to collect filesystem usage (df failed).'
        return 0
    fi
    {
        IFS= read -r header
        while read -r usage mount; do
            [[ -n $usage ]] || continue
            found=1
            if [[ ! $usage =~ ^[0-9]+%$ || -z $mount ]]; then
                processing_error "Invalid disk usage row: $usage $mount"
                continue
            fi
            report_numeric "${usage%\%}" "$DISK_PASS_THRESHOLD" "$DISK_WARNING_THRESHOLD" \
                "Disk Usage: $mount $usage"
        done
    } <<< "$rows"
    if (( found == 0 )); then processing_error 'No eligible filesystems were returned by df.'; fi
    return 0
}

check_service() {
    local state rc=0
    if ! command -v systemctl >/dev/null 2>&1; then
        processing_error 'systemctl is not installed.'
        return 0
    fi
    state=$(systemctl is-active -- "$SERVICE_NAME" 2>/dev/null) || rc=$?
    case "$state" in
        active)
            if (( rc == 0 )); then record_status PASS "Service ($SERVICE_NAME): active"
            else processing_error "Inconsistent systemctl result for $SERVICE_NAME (exit $rc)."; fi ;;
        inactive|failed|deactivating|reloading|unknown|not-found)
            record_status FAIL "Service ($SERVICE_NAME): $state" ;;
        activating|maintenance|refreshing)
            record_status WARN "Service ($SERVICE_NAME): $state" ;;
        *) processing_error "Cannot determine service state for $SERVICE_NAME (systemctl exit $rc)." ;;
    esac
}

check_network() {
    local http_code rc=0
    if ! command -v curl >/dev/null 2>&1; then
        processing_error 'curl is not installed.'
        return 0
    fi
    # --disable first prevents ~/.curlrc from silently changing check behavior.
    http_code=$(curl --disable --silent --show-error --location --globoff \
        --proto '=http,https' --proto-redir '=http,https' \
        --output /dev/null --connect-timeout "$CURL_TIMEOUT" --max-time "$CURL_TIMEOUT" \
        --write-out '%{http_code}' -- "$TEST_URL" 2>/dev/null) || rc=$?
    if (( rc != 0 )); then
        case "$rc" in
            1|2|3|4|23|26|27|43|48|127) processing_error "curl could not perform the HTTP check (exit $rc)." ;;
            *) record_status FAIL "Network ($TEST_URL): HTTP request failed (curl exit $rc)" ;;
        esac
        return 0
    fi
    case "$http_code" in
        2[0-9][0-9]|3[0-9][0-9]) record_status PASS "Network ($TEST_URL): HTTP $http_code" ;;
        4[0-9][0-9]|5[0-9][0-9]) record_status FAIL "Network ($TEST_URL): HTTP $http_code" ;;
        1[0-9][0-9]) record_status WARN "Network ($TEST_URL): unexpected HTTP $http_code" ;;
        *) processing_error "Unexpected curl HTTP status: $http_code" ;;
    esac
}

print_overall_status() {
    local overall color
    if (( EXECUTION_ERRORS > 0 )); then
        overall=UNKNOWN; color="$RED"
    else
        case "$OVERALL_EXIT" in
            0) overall=HEALTHY; color="$GREEN" ;;
            1) overall=WARNING; color="$YELLOW" ;;
            *) overall=CRITICAL; color="$RED" ;;
        esac
    fi
    printf '\n============ Server Health Summary ============\n'
    printf 'PASS: %d\nWARN: %d\nFAIL: %d\n' "$PASS_COUNT" "$WARN_COUNT" "$FAIL_COUNT"
    printf 'Execution errors: %d\n' "$EXECUTION_ERRORS"
    printf 'Overall Status: %s%s%s\n' "$color" "$overall" "$NC"
    if (( EXECUTION_ERRORS > 0 )); then
        printf 'Worst recorded severity: %d (0=PASS, 1=WARN, 2=FAIL)\n' "$OVERALL_EXIT"
        printf 'Exit Code: 4\n'
    else
        printf 'Exit Code: %d\n' "$OVERALL_EXIT"
    fi
}

main() {
    parse_args "$@"
    if ! command -v awk >/dev/null 2>&1; then
        processing_error 'awk is required but unavailable.'
    elif validate_config; then
        printf '============ DevOps Server Health Check ========\n'
        check_hostname
        check_uptime
        check_cpu_load
        check_memory
        check_disk_usage
        check_service
        check_network
    fi
    print_overall_status
    if (( EXECUTION_ERRORS > 0 )); then return 4; fi
    return "$OVERALL_EXIT"
}

# Enable sourcing for isolated function tests without running the checks.
if [[ ${BASH_SOURCE[0]} == "$0" ]]; then
    main "$@"
    exit $?
fi

