CONTEXT_PL="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/context.pl"

review_cleanup() {
    trap - ERR
    set +e
    deep_stop
    if [ -n "$TEST_PID" ]; then wait "$TEST_PID" 2>/dev/null; fi
    if [ -n "$TEST_WT" ]; then cleanup_worktree "$TEST_WT" >/dev/null 2>&1; fi
    if [ -n "$REVIEW_WT" ]; then cleanup_worktree "$REVIEW_WT" >/dev/null 2>&1; fi
    rm -rf "$REVIEW_TMP"
}

review_mode() {
    local requested="$1" exists=no
    LAST_SHA="$(reviewed_get "$REPO" "$PR")"
    if git -C "$REVIEW_WT" merge-base --is-ancestor "$LAST_SHA" "$HEAD_SHA" 2>/dev/null; then exists=yes; fi
    case "$requested" in full) requested=review ;; update) requested=update-review ;; *) return 1 ;; esac
    MODE="$(resolve_mode "$requested" "$HEAD_SHA" "$LAST_SHA" "$exists")"
    FALLBACK_NOTE=''
    if [ "$MODE" = fallback ]; then
        MODE=full
        FALLBACK_NOTE='No usable previous review — doing a full review.'
    fi
}

review_noop() {
    printf 'No new commits since last review.\n%s\n' "$MARKER" > "$REVIEW_TMP/comment"
    post_once "$REVIEW_TMP/comment"
    finish_reactions THUMBS_UP
}

execute_tests() {
    local rc=0
    (cd "$TEST_WT" && run_with_timeout "$TEST_TIMEOUT_SECS" bash -c "$1") > "$REVIEW_TMP/test.log" 2>&1 || rc=$?
    if [ "$rc" -eq 124 ]; then
        printf 'timed out after %ss\n' "$TEST_TIMEOUT_SECS"
    else
        printf 'exit %s\n' "$rc"
    fi
    tail -n 200 "$REVIEW_TMP/test.log"
}

review_tests_start() {
    local decision
    decision="$(test_decision "$REPO" "$(printf '%s' "$PR_JSON" | jq -r .author)")"
    case "$decision" in
        run*)
            TEST_WT="$(prepare_worktree "$REPO" "$PR" tests "$HEAD_SHA")"
            execute_tests "${decision#*$'\t'}" > "$TEST_RESULT_FILE" &
            TEST_PID=$! ;;
        skip-untrusted) printf 'Tests skipped: PR author is not in the trusted list.\n' > "$TEST_RESULT_FILE" ;;
        not-configured) printf 'Tests not configured for this repo.\n' > "$TEST_RESULT_FILE" ;;
    esac
}

# Generated files that only bury real changes in the diff. They still appear
# in the diff stat so the reviewer knows they changed.
DIFF_EXCLUDES=(
    ':(exclude,glob)**/package-lock.json'
    ':(exclude,glob)**/yarn.lock'
    ':(exclude,glob)**/pnpm-lock.yaml'
    ':(exclude,glob)**/bun.lockb'
    ':(exclude,glob)**/Cargo.lock'
    ':(exclude,glob)**/Gemfile.lock'
    ':(exclude,glob)**/composer.lock'
    ':(exclude,glob)**/poetry.lock'
    ':(exclude,glob)**/go.sum'
    ':(exclude,glob)**/*.min.js'
    ':(exclude,glob)**/*.min.css'
)

diff_content() {
    git -C "$REVIEW_WT" diff --no-ext-diff --no-textconv "$1" "$2" -- . "${DIFF_EXCLUDES[@]}" > "$3"
}

diff_stat() {
    git -C "$REVIEW_WT" diff --stat --no-ext-diff --no-textconv "$1" "$2" > "$3"
}

build_context_pack() {
    perl "$CONTEXT_PL" "$REVIEW_WT" "$DIFF_FILE" "$MODE" "$PREV_REVIEW_FILE" "$CHANGED_FILES_FILE" "$REFERENCES_FILE"
}

review_inputs() {
    local base merge_base body
    base="$(printf '%s' "$PR_JSON" | jq -r .baseRefName)"
    merge_base="$(git -C "$REVIEW_WT" merge-base "origin/$base" "$HEAD_SHA")"
    if [ "$MODE" = update ]; then
        diff_content "$LAST_SHA" "$HEAD_SHA" "$DIFF_FILE"
        diff_stat "$LAST_SHA" "$HEAD_SHA" "$DIFF_STAT_FILE"
        diff_stat "$merge_base" "$HEAD_SHA" "$FULL_STAT_FILE"
    else
        diff_content "$merge_base" "$HEAD_SHA" "$DIFF_FILE"
        diff_stat "$merge_base" "$HEAD_SHA" "$DIFF_STAT_FILE"
    fi
    base_file "$REPO" "$base" REVIEW.md > "$REPO_REVIEW_MD_FILE"
    prev_review "$REPO" "$PR" > "$PREV_REVIEW_FILE"
    build_context_pack
    body="$(comment_body "$COMMENT_ID")"
    FOCUS="$(parse_command "$body")"
    FOCUS="${FOCUS#*$'\t'}"
}

review_wait_tests() {
    if [ -n "$TEST_PID" ]; then wait "$TEST_PID"; TEST_PID=''; fi
}

# The one-call review needs its single prompt now; a deep review builds one
# prompt per stage later.
review_data() {
    review_inputs
    if [ "$DEPTH" = deep ]; then return; fi
    review_wait_tests
    build_review_prompt "$REVIEW_TMP/prompt" "$MODE"
}

review_quick() {
    engine_text "$REPO" "$REVIEW_TIMEOUT_SECS" "$REVIEW_WT" "$REVIEW_TMP/output" "$REVIEW_TMP/prompt"
    validate_review "$REVIEW_TMP/output"
}

review_run() {
    case "$DEPTH" in
        quick) review_quick ;;
        deep) deep_review ;;
        *) log "Unknown review depth for $REPO"; return 1 ;;
    esac
}

# Footer in normal text size, signed so readers know a bot wrote the review.
review_footer() {
    local label='Full review' login author='a PR review bot'
    if [ "$MODE" = update ]; then label='Update review'; fi
    login="$(bot_login 2>/dev/null)" || login=''
    if [ -n "$login" ]; then author="@$login's PR review bot"; fi
    printf '\n\n---\n\n**%s** at `%s` · comment `/%s-update-review` after your next push · `/%s-memorize <lesson>` to teach me\n\n' "$label" "${HEAD_SHA:0:7}" "$CMD_PREFIX" "$CMD_PREFIX"
    printf '🤖 This review was written by %s, not typed by hand.\n%s\n' "$author" "$MARKER"
}

review_notes() {
    local note
    for note in "$FALLBACK_NOTE" "${PARTIAL_NOTE:-}"; do
        if [ -n "$note" ]; then printf '%s\n\n' "$note"; fi
    done
}

review_publish() {
    {
        review_notes
        cat "$REVIEW_TMP/output"
        review_footer
    } > "$REVIEW_TMP/comment"
    post_once "$REVIEW_TMP/comment"
    reviewed_set "$REPO" "$PR" "$HEAD_SHA"
    finish_reactions HOORAY
    log "Reviewed $REPO#$PR $HEAD_SHA ($MODE)"
}

review_main() {
    local requested="$1"
    REVIEW_KIND=review
    REPO="$2" PR="$3" COMMENT_ID="$4"
    REVIEW_TMP="$(mktemp -d)"
    REVIEW_WT='' TEST_WT='' TEST_PID='' DEEP_PIDS='' POST_ATTEMPTED=no HAS_EYES=yes
    trap review_cleanup EXIT
    trap 'command_failed "$?" "Review failed: $PHASE. Comment the command again to retry." "$REVIEW_TMP"' ERR
    PHASE='could not prepare PR'
    add_reaction EYES
    PR_JSON="$(pr_meta "$REPO" "$PR")"
    REVIEW_WT="$(prepare_worktree "$REPO" "$PR" review)"
    HEAD_SHA="$(git -C "$REVIEW_WT" rev-parse HEAD)"
    PR_JSON="$(printf '%s' "$PR_JSON" | jq --arg sha "$HEAD_SHA" '.headRefOid = $sha')"
    review_mode "$requested"
    DEPTH="$(repo_depth "$REPO")"
    if [ "$MODE" = noop ]; then review_noop; return; fi
    DIFF_FILE="$REVIEW_TMP/diff" DIFF_STAT_FILE="$REVIEW_TMP/diff-stat" FULL_STAT_FILE="$REVIEW_TMP/full-stat"
    CHANGED_FILES_FILE="$REVIEW_TMP/changed-files" REFERENCES_FILE="$REVIEW_TMP/references"
    TEST_RESULT_FILE="$REVIEW_TMP/tests" PREV_REVIEW_FILE="$REVIEW_TMP/previous"
    REPO_REVIEW_MD_FILE="$REVIEW_TMP/base-rules"
    PHASE='could not prepare review context'
    review_tests_start
    review_data
    PHASE='The review engine failed, timed out, or returned an invalid review'
    review_run
    PHASE='could not publish review'
    review_publish
}
