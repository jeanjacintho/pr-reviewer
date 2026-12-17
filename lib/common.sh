# Shared configuration and process boundaries. Bash 3.2 compatible.
ROOT="${PR_REVIEWER_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
CMD_PREFIX="${CMD_PREFIX:-jeanjacintho}"
REVIEW_TIMEOUT_SECS="${REVIEW_TIMEOUT_SECS:-1200}"
TEST_TIMEOUT_SECS="${TEST_TIMEOUT_SECS:-900}"
CODEX_MODEL="${CODEX_MODEL:-}"
DEEP_PARALLEL="${DEEP_PARALLEL:-3}"
STAGE_TIMEOUT_SECS="${STAGE_TIMEOUT_SECS:-600}"
GH_RETRY_ATTEMPTS="${GH_RETRY_ATTEMPTS:-4}"
GH_RETRY_DELAY="${GH_RETRY_DELAY:-3}"
PROMPT_BLOCK_MAX_BYTES="${PROMPT_BLOCK_MAX_BYTES:-16000}"
PROMPT_DIFF_MAX_BYTES="${PROMPT_DIFF_MAX_BYTES:-64000}"
CLAUDE_TOOL_CALLS="${CLAUDE_TOOL_CALLS:-8}"
CLAUDE_TOOL_BYTES="${CLAUDE_TOOL_BYTES:-160000}"
ADAPTIVE_EFFORT="${ADAPTIVE_EFFORT:-1}"
ADAPTIVE_EFFORT_BYTES="${ADAPTIVE_EFFORT_BYTES:-12000}"
if [ -f "${PR_REVIEWER_CONFIG:-$ROOT/config.sh}" ]; then
    . "${PR_REVIEWER_CONFIG:-$ROOT/config.sh}"
fi
STATE_DIR="$ROOT/state"
WORK_DIR="$ROOT/work"
MARKER="<!-- ${CMD_PREFIX}-reviewer -->"

log() {
    mkdir -p "$STATE_DIR"
    if [ -f "$STATE_DIR/poll.log" ]; then
        [ "$(wc -c < "$STATE_DIR/poll.log")" -le 1048576 ] || mv "$STATE_DIR/poll.log" "$STATE_DIR/poll.log.1"
    fi
    printf '%s %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$*" >> "$STATE_DIR/poll.log"
}

run_with_timeout() {
    perl -MPOSIX=setpgid -e '
        my $seconds = shift;
        my $pid = fork(); defined $pid or die "fork: $!";
        if (!$pid) { setpgid(0,0); exec @ARGV; exit 127; }
        setpgid($pid,$pid);
        $SIG{ALRM} = sub { kill "TERM", -$pid; select undef,undef,undef,0.1;
            kill "KILL", -$pid; waitpid($pid,0); exit 124; };
        $SIG{TERM} = $SIG{INT} = $SIG{ALRM};
        alarm $seconds;
        waitpid($pid,0);
        my $status = $?; alarm 0;
        exit(($status & 127) ? 128 + ($status & 127) : $status >> 8);
    ' "$@"
}

# Lowers the effort only where it is cheap: small incremental updates and
# memorize use low; full reviews and the deep stages keep the repo setting.
# ADAPTIVE_EFFORT=0 restores the configured effort everywhere.
review_effort() {
    local repo="$1" effort size
    effort="$(repo_effort "$repo")"
    if [ "${ADAPTIVE_EFFORT:-1}" = 0 ]; then printf '%s\n' "$effort"; return; fi
    if [ "${REVIEW_KIND:-}" = memorize ] || [ "${DEEP_STAGE:-}" = intent ]; then
        printf 'low\n'
        return
    fi
    if [ "${REVIEW_KIND:-}" = review ]; then
        if [ "${MODE:-}" = update ]; then
            if [ -f "${DIFF_FILE:-}" ]; then
                size="$(wc -c < "$DIFF_FILE" | tr -d ' ')"
                if [ "$size" -le "${ADAPTIVE_EFFORT_BYTES:-12000}" ]; then printf 'low\n'; return; fi
            fi
        fi
    fi
    printf '%s\n' "$effort"
}
