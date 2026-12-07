#!/usr/bin/env bash
# ==========================================================
# Log Analyzer Automated Regression Tests
# Jira: DEVOPS-012-H (Parent: DEVOPS-012)
# Run: bash tests/bash/test-log-analyzer.sh
# Run as a non-root Linux user for the unreadable-file test.
# ==========================================================

# Explicitly check test results so one failure does not stop the suite.
set -uo pipefail

ROOT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)" || exit 1
ANALYZER="$ROOT_DIR/scripts/bash/log-analyzer.sh"
SAMPLE="$ROOT_DIR/tests/logs/sample.log"
PASS_COUNT=0
FAIL_COUNT=0
RC=0

fatal() {
    printf '[ERROR] %s\n' "$*" >&2
    exit 1
}

for utility in bash grep awk sort uniq sed tail wc cat sha256sum mktemp chmod rm mkdir ln env; do
    command -v "$utility" >/dev/null 2>&1 || fatal "Required utility missing: $utility"
done
[[ -f "$ANALYZER" && -r "$ANALYZER" ]] || fatal "Analyzer not found or unreadable: $ANALYZER"
[[ -f "$SAMPLE" && -r "$SAMPLE" ]] || fatal "Controlled sample not found or unreadable: $SAMPLE"

WORK_DIR="$(mktemp -d)" || fatal 'Cannot create temporary test directory.'
cleanup() {
    rm -rf -- "$WORK_DIR"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM
STDOUT="$WORK_DIR/stdout"
STDERR="$WORK_DIR/stderr"
BEFORE="$(sha256sum -- "$SAMPLE")" || fatal 'Cannot checksum controlled sample.'

# Create synthetic fixtures only; never change permissions or content of SAMPLE.
EMPTY="$WORK_DIR/empty.log"
CLEAN="$WORK_DIR/clean.log"
SPACES="$WORK_DIR/log with spaces.log"
UNREADABLE="$WORK_DIR/unreadable.log"
NO_NEWLINE="$WORK_DIR/no-newline.log"
EVENTS="$WORK_DIR/events.log"
LITERAL="$WORK_DIR/literal.log"
BROKEN="$WORK_DIR/broken.log"
: > "$EMPTY" || fatal 'Cannot create empty fixture.'
printf '%s\n' 'INFO Application started' 'INFO Request completed' > "$CLEAN" || fatal 'Cannot create clean fixture.'
printf '%s\n' 'ERROR Database connection unavailable' 'INFO Application started' > "$SPACES" || fatal 'Cannot create spaced-path fixture.'
printf '%s\n' 'ERROR Synthetic event' > "$UNREADABLE" || fatal 'Cannot create permission fixture.'
chmod 000 "$UNREADABLE" || fatal 'Cannot set fixture permissions.'
printf '%s\n%s' 'INFO Application started' 'ERROR Last entry' > "$NO_NEWLINE" || fatal 'Cannot create unterminated-line fixture.'
printf '%s\n' 'INFO a.b' 'INFO axb' 'INFO -flag' 'INFO errorless operation' 'INFO forewarning received' > "$LITERAL" || fatal 'Cannot create literal fixture.'
ln -s "$WORK_DIR/absent.log" "$BROKEN" || fatal 'Cannot create broken symlink fixture.'

# 15 distinct relevant lines, one repeated twice, with nonmatching lines interleaved.
# The final ten relevant events are independently specified below.
{
    printf '%s\n' 'ERROR Repeat issue' 'ERROR Repeat issue'
    for ((i=1; i<=14; i++)); do
        printf 'WARN Event %02d\n' "$i"
        printf 'INFO Routine entry %02d\n' "$i"
    done
} > "$EVENTS" || fatal 'Cannot create frequency/recent-event fixture.'
EXPECTED_RECENT="$WORK_DIR/expected-recent"
for ((i=5; i<=14; i++)); do
    printf 'WARN Event %02d\n' "$i"
done > "$EXPECTED_RECENT" || fatal 'Cannot create expected recent events.'

# Deterministic processing failures, isolated to the analyzer subprocess.
for utility in grep sort tail; do
    mock_dir="$WORK_DIR/mock-$utility"
    mkdir -p -- "$mock_dir" || fatal 'Cannot create mock directory.'
    printf '#!/usr/bin/env bash\nprintf "[MOCK] %s failure\\n" >&2\nexit 2\n' "$utility" > "$mock_dir/$utility" || fatal 'Cannot write mock utility.'
    chmod +x "$mock_dir/$utility" || fatal 'Cannot make mock executable.'
done

# Capture status without relying on set -e; preserve stdout and stderr separately.
capture() {
    if env NO_COLOR=1 LC_ALL=C TMPDIR="$WORK_DIR" "$@" > "$STDOUT" 2> "$STDERR"; then
        RC=0
    else
        RC=$?
    fi
    return 0
}

analyze() {
    capture bash "$ANALYZER" "$@"
}

assert_rc() {
    if [[ "$RC" != "$1" ]]; then
        printf '  Expected exit %s; got %s.\n' "$1" "$RC" >&2
        return 1
    fi
}

assert_output() {
    if ! grep -Eq -- "$1" "$STDOUT"; then
        printf '  Missing expected stdout pattern: %s\n' "$1" >&2
        return 1
    fi
}

assert_error() {
    if ! grep -Eq -- "$1" "$STDERR"; then
        printf '  Missing expected stderr pattern: %s\n' "$1" >&2
        return 1
    fi
}

assert_no_summary() {
    if grep -Fq -- 'Overall Analysis Summary' "$STDOUT"; then
        printf '  Unexpected completed summary after a failure.\n' >&2
        return 1
    fi
}

assert_no_analysis() {
    if grep -Eq -- 'Entry Counts|Custom Pattern Analysis|Frequently Occurring Relevant Messages|Recent Relevant Events|Overall Analysis Summary' "$STDOUT"; then
        printf '  Analysis ran despite invalid input.\n' >&2
        return 1
    fi
}

# Read only the indicated report section, not repeated lines elsewhere.
section() {
    awk -v title="$1" 'index($0,title) { active=1; next } active && /^[[:space:]]*$/ { exit } active { print }' "$STDOUT"
}

run_test() {
    local name="$1"
    shift
    : > "$STDOUT" || fatal 'Cannot reset stdout capture.'
    : > "$STDERR" || fatal 'Cannot reset stderr capture.'
    if "$@"; then
        PASS_COUNT=$((PASS_COUNT + 1))
        printf '[PASS] %s\n' "$name"
    else
        FAIL_COUNT=$((FAIL_COUNT + 1))
        printf '[FAIL] %s\n' "$name"
        if [[ -s "$STDERR" ]]; then
            printf '  Analyzer stderr:\n'
            sed -n '1,12p' "$STDERR"
        fi
        if [[ -s "$STDOUT" ]]; then
            printf '  Analyzer stdout (first 30 lines):\n'
            sed -n '1,30p' "$STDOUT"
        fi
    fi
}

check_syntax() {
    capture bash -n "$ANALYZER"
    assert_rc 0
}

check_valid() {
    analyze "$SAMPLE"
    assert_rc 0 && assert_output '^Total Log Entries:[[:space:]]+10$' &&
        assert_output 'Overall Analysis Summary' &&
        ! grep -Fq 'Custom Pattern Analysis' "$STDOUT" && [[ ! -s "$STDERR" ]]
}

check_metric() {
    analyze "$SAMPLE"
    assert_rc 0 && assert_output "$1"
}

check_frequency() {
    local ranked first
    analyze "$SAMPLE"
    assert_rc 0 || return 1
    ranked="$(section 'Frequently Occurring Relevant Messages')" || return 1
    first="${ranked%%$'\n'*}"
    [[ "$first" =~ ^[[:space:]]*2[[:space:]]+ERROR[[:space:]]Database[[:space:]]connection[[:space:]]unavailable$ ]]
}

check_top_ten() {
    local ranked count
    analyze "$EVENTS"
    assert_rc 0 || return 1
    ranked="$(section 'Frequently Occurring Relevant Messages')" || return 1
    count="$(printf '%s\n' "$ranked" | awk 'END {print NR+0}')" || return 1
    [[ "$count" == 10 ]] || { printf '  Expected 10 ranked messages; got %s.\n' "$count" >&2; return 1; }
    printf '%s\n' "$ranked" | awk 'NR==1 && ($1!=2 || $2!="ERROR" || $3!="Repeat" || $4!="issue") {bad=1} NR>1 && ($1!=1 || $1>prev) {bad=1} {prev=$1} END {exit (bad || NR!=10)}'
}

check_recent() {
    local actual expected
    analyze "$EVENTS"
    assert_rc 0 || return 1
    actual="$(section 'Recent Relevant Events')" || return 1
    expected="$(cat -- "$EXPECTED_RECENT")" || return 1
    [[ "$actual" == "$expected" ]] || { printf '  Recent events differ from the expected last ten relevant lines.\n' >&2; return 1; }
}

check_custom() {
    local pattern="$1" expected_count="$2" expected_line="$3" source="${4:-$SAMPLE}" custom count
    analyze "$source" "$pattern"
    assert_rc 0 || return 1
    custom="$(section '===== Custom Pattern Analysis =====')" || return 1
    printf '%s\n' "$custom" | grep -Fxq -- "Search Pattern: $pattern" || return 1
    printf '%s\n' "$custom" | grep -Fxq -- "Matching Entries: $expected_count" || return 1
    if [[ "$expected_count" == 0 ]]; then
        printf '%s\n' "$custom" | grep -Fxq -- '[INFO] No entries match the supplied pattern.'
    else
        # Every displayed matching line must equal the expected synthetic entry.
        count="$(printf '%s\n' "$custom" | awk -v expected="$expected_line" 'NR>2 {if ($0 != expected) bad=1; n++} END {if (bad) exit 1; print n+0}')" || return 1
        [[ "$count" == "$expected_count" ]]
    fi
}

check_zero_counts() {
    analyze "$1"
    assert_rc 0 && assert_output "^Total Log Entries:[[:space:]]+$2$" &&
        assert_output '^Error Entries:[[:space:]]+0$' &&
        assert_output '^Warning Entries:[[:space:]]+0$' &&
        assert_output '^Failed / Denied Entries:[[:space:]]+0$' &&
        assert_output '^Distinct Matching Lines:[[:space:]]+0$' &&
        assert_output 'No recurring relevant messages found\.' &&
        assert_output 'No relevant error, warning, or failure events found\.'
}

check_invalid() {
    local message="$1"
    shift
    analyze "$@"
    assert_rc 2 && assert_error "$message" && assert_no_analysis
}

check_unreadable() {
    if [[ -r "$UNREADABLE" ]]; then
        printf '  Permission test cannot be enforced. Run as a non-root Linux user.\n' >&2
        return 1
    fi
    check_invalid 'not readable' "$UNREADABLE"
}

check_processing_failure() {
    local utility="$1"
    capture env PATH="$WORK_DIR/mock-$utility:$PATH" bash "$ANALYZER" "$SAMPLE"
    assert_rc 1 && assert_error "\[MOCK\] $utility failure" && assert_error '\[ERROR\]' && assert_no_summary
}

check_help() {
    analyze "$1"
    assert_rc 0 && assert_output '^Usage:' && [[ ! -s "$STDERR" ]] && assert_no_analysis
}

check_spaces() {
    analyze "$SPACES"
    assert_rc 0 && assert_output '^Total Log Entries:[[:space:]]+2$' && assert_output '^Error Entries:[[:space:]]+1$'
}

check_no_newline() {
    analyze "$NO_NEWLINE"
    assert_rc 0 && assert_output '^Total Log Entries:[[:space:]]+2$' && assert_output '^Error Entries:[[:space:]]+1$'
}

check_integrity() {
    local after
    after="$(sha256sum -- "$SAMPLE")" || return 1
    [[ "$BEFORE" == "$after" ]] || { printf '  Controlled sample checksum changed.\n' >&2; return 1; }
}

printf '===== Log Analyzer Test Results =====\n'
run_test 'Bash syntax validation' check_syntax
run_test 'Valid sample log / default analysis (exit 0)' check_valid
run_test 'Error detection: 4 entries' check_metric '^Error Entries:[[:space:]]+4$'
run_test 'Warning detection: 2 entries' check_metric '^Warning Entries:[[:space:]]+2$'
run_test 'Failure detection: 3 entries' check_metric '^Failed / Denied Entries:[[:space:]]+3$'
run_test 'Overlapping categories: 8 distinct matching lines' check_metric '^Distinct Matching Lines:[[:space:]]+8$'
run_test 'Frequency analysis: database error occurs twice' check_frequency
run_test 'Frequency ranking and top-ten limit' check_top_ten
run_test 'Recent relevant events: last ten in file order' check_recent
run_test 'Custom pattern: database (2 matches)' check_custom 'database' 2 'ERROR Database connection unavailable'
run_test 'Custom pattern: no matches' check_custom 'zzzz_no_such_event_zzzz' 0 ''
run_test 'Custom pattern: spaces' check_custom 'access denied' 1 'ERROR Access denied'
run_test 'Custom pattern: mixed case' check_custom 'DaTaBaSe' 2 'ERROR Database connection unavailable'
run_test 'Custom pattern: literal metacharacters' check_custom 'a.b' 1 'INFO a.b' "$LITERAL"
run_test 'Custom pattern: leading hyphen' check_custom '-flag' 1 'INFO -flag' "$LITERAL"
run_test 'Empty log (exit 0)' check_zero_counts "$EMPTY" 0
run_test 'No relevant events (exit 0)' check_zero_counts "$CLEAN" 2
run_test 'Default categories match whole words' check_zero_counts "$LITERAL" 5
run_test 'Missing argument (exit 2)' check_invalid '\[ERROR\].*argument'
run_test 'Empty argument (exit 2)' check_invalid '\[ERROR\].*argument' ''
run_test 'Unexpected third argument (exit 2)' check_invalid '\[ERROR\].*arguments' "$SAMPLE" 'database' 'extra'
run_test 'Unknown option (exit 2)' check_invalid '\[ERROR\].*option' '--unknown'
run_test 'Nonexistent file (exit 2)' check_invalid '\[ERROR\].*(does not exist|cannot be accessed)' "$WORK_DIR/absent.log"
run_test 'Directory supplied (exit 2)' check_invalid '\[ERROR\].*not a regular file' "$WORK_DIR"
run_test 'Broken symlink (exit 2)' check_invalid '\[ERROR\].*(Symbolic link|broken symbolic link)' "$BROKEN"
run_test 'Unreadable file (exit 2)' check_unreadable
run_test 'File path contains spaces' check_spaces
run_test 'Final entry without trailing newline' check_no_newline
run_test 'Simulated grep processing failure (exit 1)' check_processing_failure grep
run_test 'Simulated sort processing failure (exit 1)' check_processing_failure sort
run_test 'Simulated tail processing failure (exit 1)' check_processing_failure tail
run_test 'Help option --help (exit 0)' check_help --help
run_test 'Help option -h (exit 0)' check_help -h
run_test 'Source log integrity (SHA-256)' check_integrity

printf '\nTests passed: %s\nTests failed: %s\n' "$PASS_COUNT" "$FAIL_COUNT"
if (( FAIL_COUNT > 0 )); then
    printf 'Overall Test Result: FAIL\n'
    exit 1
fi
printf 'Overall Test Result: PASS\n'
exit 0

