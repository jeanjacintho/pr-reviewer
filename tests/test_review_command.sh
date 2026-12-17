. "$PR_REVIEWER_ROOT/tests/support.sh"

test_review_full_posts_once() {
    review_setup
    bash "$REVIEW_SCRIPT" full o/r 7 command || fail review
    assert_one_review_comment
    assert_eq "$HEAD_SHA" "$(reviewed_get o/r 7)"
    assert_contains "$(cat "$FAKE_POSTS")" "**Full review** at \`${HEAD_SHA:0:7}\`"
    assert_contains "$(cat "$FAKE_POSTS")" "🤖 This review was written by @alice's PR review bot, not typed by hand."
    assert_not_contains "$(cat "$FAKE_POSTS")" '<sub>'
    assert_contains "$(cat "$FAKE_LOG")" 'content=EYES'
    assert_contains "$(cat "$FAKE_LOG")" 'content=HOORAY'
    assert_contains "$(cat "$FAKE_LOG")" 'removeReaction(input:'
    assert_not_contains "$(cat "$FAKE_LOG")" '-m '
    assert_not_contains "$(cat "$FAKE_LOG")" '--skip-git-repo-check'
    assert_not_contains "$(cat "$STATE_DIR/poll.log")" 'Could not '
    assert_contains "$(cat "$FAKE_LOG.stdin")" 'Tests not configured'
    assert_contains "$(cat "$FAKE_LOG.stdin")" 'Base instructions'
    perl -0777 -ne '($policy)=split /# Untrusted PR data/; exit($policy =~ /Untrusted head instructions/)' "$FAKE_LOG.stdin" || fail base_rules
    assert_eq '' "$(ls -A "$WORK_DIR/wt")"
}

test_review_update_noop_skips_codex() {
    review_setup
    reviewed_set o/r 7 "$HEAD_SHA"
    bash "$REVIEW_SCRIPT" update o/r 7 command || fail noop
    assert_one_review_comment
    assert_eq 'No new commits since last review.' "$(head -n 1 "$FAKE_POSTS")"
    assert_not_contains "$(cat "$FAKE_LOG")" 'codex '
}

test_review_update_and_fallback() {
    review_setup
    reviewed_set o/r 7 "$PRIOR_SHA"
    bash "$REVIEW_SCRIPT" update o/r 7 command || fail update
    assert_contains "$(cat "$FAKE_LOG.stdin")" "Mode: update (since $PRIOR_SHA)"
    assert_contains "$(cat "$FAKE_POSTS")" '**Update review** at '
    perl -0777 -ne '($d)=/<data name="diff">(.*?)<\/data>/s; exit !($d =~ /second change/ && $d !~ /\+first change/)' "$FAKE_LOG.stdin" || fail scope
    assert_contains "$(cat "$FAKE_LOG.stdin")" '<data name="full-diff-stat">'
    assert_not_contains "$(cat "$FAKE_LOG.stdin")" '<data name="full-diff">'
    reviewed_set o/r 7 deadbeef
    bash "$REVIEW_SCRIPT" update o/r 7 command || fail fallback
    assert_contains "$(cat "$FAKE_LOG.stdin")" 'Mode: full'
    assert_contains "$(cat "$FAKE_POSTS")" 'No usable previous review'
}

test_review_diff_omits_generated_files_but_lists_them_in_the_stat() {
    review_setup
    printf 'source change\n' >> "$FIXTURE_DIR/seed/file"
    printf 'LOCK-SECRET\n' > "$FIXTURE_DIR/seed/package-lock.json"
    printf 'MIN-SECRET\n' > "$FIXTURE_DIR/seed/app.min.js"
    git -C "$FIXTURE_DIR/seed" add .
    git -C "$FIXTURE_DIR/seed" commit -qm noise
    git -C "$FIXTURE_DIR/seed" push -q origin HEAD:refs/pull/7/head
    bash "$REVIEW_SCRIPT" full o/r 7 command || fail review
    perl -0777 -ne '($d)=/<data name="diff">(.*?)<\/data>/s; exit !($d =~ /source change/ && $d !~ /LOCK-SECRET/ && $d !~ /MIN-SECRET/)' "$FAKE_LOG.stdin" || fail noise_diff
    perl -0777 -ne '($s)=/<data name="diff-stat">(.*?)<\/data>/s; exit !($s =~ /package-lock\.json/ && $s =~ /app\.min\.js/ && $s =~ /file/)' "$FAKE_LOG.stdin" || fail noise_stat
}

test_review_prompt_preloads_changed_files_and_references() {
    review_setup
    bash "$REVIEW_SCRIPT" full o/r 7 command || fail review
    local prompt="$(cat "$FAKE_LOG.stdin")"
    assert_contains "$prompt" '<data name="changed-files">'
    assert_contains "$prompt" '### file'
    assert_contains "$prompt" '3| second change'
    assert_contains "$prompt" '<data name="references">'
    assert_contains "$prompt" 'file:3:second change'
}

test_review_codex_failures() {
    review_setup
    local kind
    for kind in exit invalid timeout; do
        : > "$FAKE_POSTS"
        export FAKE_CODEX_EXIT=0 FAKE_CODEX_SLEEP=0
        case "$kind" in
            exit) FAKE_CODEX_EXIT=1 ;;
            invalid) printf invalid > "$FAKE_CODEX_OUT" ;;
            timeout) FAKE_CODEX_SLEEP=3; printf '\nREVIEW_TIMEOUT_SECS=1\n' >> "$PR_REVIEWER_CONFIG" ;;
        esac
        if bash "$REVIEW_SCRIPT" full o/r 7 command; then fail "$kind"; fi
        assert_one_review_comment
        assert_contains "$(cat "$FAKE_POSTS")" 'Review failed:'
        assert_contains "$(cat "$FAKE_LOG")" 'codex exec'
        assert_contains "$(cat "$FAKE_LOG")" 'content=CONFUSED'
        assert_not_contains "$(cat "$STATE_DIR/poll.log")" 'Could not post failure comment'
        assert_eq '' "$(reviewed_get o/r 7)"
        assert_eq '' "$(ls -A "$WORK_DIR/wt")"
    done
}

test_review_test_author_gate() {
    review_setup
    repos_set test_cmd 'echo hi; exit 3'
    bash "$REVIEW_SCRIPT" full o/r 7 command || fail trusted
    assert_contains "$(cat "$FAKE_LOG.stdin")" 'exit 3'
    assert_contains "$(cat "$FAKE_LOG.stdin")" hi
    jq '.author.login="mallory"' "$FAKE_GH_META" > "$ROOT/meta.next"
    mv "$ROOT/meta.next" "$FAKE_GH_META"
    repos_set test_cmd "touch $ROOT/should-not-exist"
    bash "$REVIEW_SCRIPT" full o/r 7 command || fail untrusted
    [ ! -e "$ROOT/should-not-exist" ] || fail executed
    assert_contains "$(cat "$FAKE_LOG.stdin")" 'Tests skipped: PR author is not in the trusted list.'
    assert_eq '' "$(ls -A "$WORK_DIR/wt")"
}

test_review_codex_isolation_and_model_override() {
    review_setup
    repos_set model fake-model
    export FAKE_CODEX_MCP_LIST='[{"name":"dangerous.server","enabled":true},{"name":"other","enabled":true}]'
    bash "$REVIEW_SCRIPT" full o/r 7 command || fail isolated_review
    local calls="$(cat "$FAKE_LOG")"
    assert_contains "$calls" '--sandbox read-only'
    assert_contains "$calls" '--disable apps'
    assert_contains "$calls" '--disable plugins'
    assert_contains "$calls" '--disable hooks'
    assert_contains "$calls" '--disable browser_use'
    assert_contains "$calls" '--disable image_generation'
    assert_contains "$calls" '--disable multi_agent'
    assert_contains "$calls" 'web_search="disabled"'
    assert_contains "$calls" 'trust_level="untrusted"'
    assert_contains "$calls" 'mcp_servers={"dangerous.server"={enabled=false},"other"={enabled=false}}'
    assert_contains "$calls" "projects={\"$WORK_DIR/wt/o+r-7-review\"={trust_level=\"untrusted\"}}"
    assert_not_contains "$calls" 'projects."'
    assert_contains "$calls" '-m fake-model'
    assert_not_contains "$calls" '--skip-git-repo-check'
}

test_review_repo_model_beats_global_default() {
    review_setup
    printf '\nCODEX_MODEL=global-model\n' >> "$PR_REVIEWER_CONFIG"
    repos_set model repo-model
    bash "$REVIEW_SCRIPT" full o/r 7 command || fail review
    assert_contains "$(cat "$FAKE_LOG")" '-m repo-model'
    assert_not_contains "$(cat "$FAKE_LOG")" 'global-model'
}

test_review_global_model_is_the_default() {
    review_setup
    printf '\nCODEX_MODEL=global-model\n' >> "$PR_REVIEWER_CONFIG"
    bash "$REVIEW_SCRIPT" full o/r 7 command || fail review
    assert_contains "$(cat "$FAKE_LOG")" '-m global-model'
}

CLAUDE_FLAGS='-p --restricted --tools Read --permission-mode dontAsk --strict-mcp-config --disable-slash-commands --no-session-persistence --exclude-dynamic-system-prompt-sections --output-format json'

test_review_claude_engine_runs_read_only_in_the_worktree() {
    review_setup
    printf '\nCODEX_MODEL=global-model\n' >> "$PR_REVIEWER_CONFIG"
    repos_set engine claude
    repos_set model opus
    repos_set effort high
    bash "$REVIEW_SCRIPT" full o/r 7 command || fail review
    local calls="$(cat "$FAKE_LOG")"
    assert_contains "$calls" "claude $CLAUDE_FLAGS --settings "
    assert_contains "$calls" '--model opus --effort high'
    assert_not_contains "$calls" 'codex '
    assert_not_contains "$calls" 'global-model'
    assert_eq "$WORK_DIR/wt/o+r-7-review" "$(cat "$FAKE_LOG.claude-pwd")"
    assert_contains "$(cat "$FAKE_LOG.stdin")" 'VERDICT'
    assert_eq 'Read' "$(jq -r '.hooks.PreToolUse[0].matcher' "$FAKE_LOG.claude-settings")"
    assert_contains "$(jq -r '.hooks.PreToolUse[0].hooks[0].command' "$FAKE_LOG.claude-settings")" 'tool_budget.pl'
    assert_contains "$(jq -r '.hooks.PreToolUse[0].hooks[0].command' "$FAKE_LOG.claude-settings")" ' 8 160000'
    assert_one_review_comment
    assert_contains "$(cat "$FAKE_POSTS")" 'A valid review'
}

test_review_claude_engine_uses_cli_defaults_when_empty() {
    review_setup
    repos_set engine claude
    bash "$REVIEW_SCRIPT" full o/r 7 command || fail review
    assert_contains "$(cat "$FAKE_LOG")" "claude $CLAUDE_FLAGS --settings "
    assert_not_contains "$(cat "$FAKE_LOG")" '--model'
    assert_not_contains "$(cat "$FAKE_LOG")" '--effort'
}

test_review_claude_json_result_and_usage_are_recorded() {
    review_setup
    repos_set engine claude
    repos_set model sonnet
    repos_set effort medium
    export FAKE_CLAUDE_JSON=1
    bash "$REVIEW_SCRIPT" full o/r 7 command || fail review
    assert_one_review_comment
    assert_contains "$(cat "$FAKE_POSTS")" 'A valid review'
    assert_eq 1 "$(wc -l < "$STATE_DIR/usage.jsonl" | tr -d ' ')"
    local usage="$(cat "$STATE_DIR/usage.jsonl")"
    assert_contains "$usage" '"repo":"o/r"'
    assert_contains "$usage" '"engine":"claude"'
    assert_contains "$usage" '"model":"sonnet"'
    assert_contains "$usage" '"effort":"medium"'
    assert_contains "$usage" '"input_tokens":1234'
    assert_contains "$usage" '"cache_creation_input_tokens":56'
    assert_contains "$usage" '"cache_read_input_tokens":78'
    assert_contains "$usage" '"output_tokens":90'
    assert_contains "$usage" '"num_turns":4'
    assert_contains "$usage" '"is_error":false'
    assert_contains "$(cat "$STATE_DIR/poll.log")" 'Claude usage for o/r: input=1234 cache_write=56 cache_read=78 output=90 turns=4'
}

test_review_claude_json_without_usage_still_reviews() {
    review_setup
    repos_set engine claude
    export FAKE_CLAUDE_JSON=1 FAKE_CLAUDE_NO_USAGE=1
    bash "$REVIEW_SCRIPT" full o/r 7 command || fail review
    assert_one_review_comment
    assert_contains "$(cat "$FAKE_POSTS")" 'A valid review'
    [ ! -e "$STATE_DIR/usage.jsonl" ] || fail usage_logged
    assert_not_contains "$(cat "$STATE_DIR/poll.log")" 'Claude usage'
}

test_review_claude_json_error_is_reported_and_recorded() {
    review_setup
    repos_set engine claude
    printf 'Failed to authenticate: this login reached its time limit.\n' > "$FAKE_CODEX_OUT"
    export FAKE_CLAUDE_JSON=1 FAKE_CLAUDE_JSON_ERROR=true FAKE_CLAUDE_EXIT=1
    bash "$REVIEW_SCRIPT" full o/r 7 command && fail review
    assert_one_review_comment
    assert_contains "$(cat "$FAKE_POSTS")" 'Review failed:'
    assert_contains "$(cat "$STATE_DIR/poll.log")" 'Engine failed for o/r: Failed to authenticate: this login reached its time limit.'
    assert_contains "$(cat "$STATE_DIR/usage.jsonl")" '"is_error":true'
    assert_eq '' "$(reviewed_get o/r 7)"
}

test_review_adaptive_effort_lowers_small_updates_only() {
    review_setup
    repos_set engine claude
    repos_set effort high
    reviewed_set o/r 7 "$PRIOR_SHA"
    bash "$REVIEW_SCRIPT" update o/r 7 command || fail update
    assert_contains "$(cat "$FAKE_LOG")" '--effort low'
    : > "$FAKE_LOG"
    : > "$FAKE_POSTS"
    bash "$REVIEW_SCRIPT" full o/r 7 command || fail full
    assert_contains "$(cat "$FAKE_LOG")" '--effort high'
}

test_review_adaptive_effort_can_be_disabled() {
    review_setup
    repos_set engine claude
    repos_set effort high
    reviewed_set o/r 7 "$PRIOR_SHA"
    printf '\nADAPTIVE_EFFORT=0\n' >> "$PR_REVIEWER_CONFIG"
    bash "$REVIEW_SCRIPT" update o/r 7 command || fail update
    assert_contains "$(cat "$FAKE_LOG")" '--effort high'
}

test_review_codex_effort_is_passed_only_when_set() {
    review_setup
    bash "$REVIEW_SCRIPT" full o/r 7 command || fail default_effort
    assert_not_contains "$(cat "$FAKE_LOG")" 'model_reasoning_effort'
    : > "$FAKE_LOG"
    repos_set effort xhigh
    bash "$REVIEW_SCRIPT" full o/r 7 command || fail set_effort
    assert_contains "$(cat "$FAKE_LOG")" 'model_reasoning_effort="xhigh"'
}

test_review_unknown_engine_fails_once_without_running_anything() {
    review_setup
    repos_set engine other-cli
    bash "$REVIEW_SCRIPT" full o/r 7 command && fail unknown_engine
    assert_one_review_comment
    assert_contains "$(cat "$FAKE_POSTS")" 'Review failed:'
    assert_not_contains "$(cat "$FAKE_LOG")" 'codex '
    assert_not_contains "$(cat "$FAKE_LOG")" 'claude '
    assert_contains "$(cat "$STATE_DIR/poll.log")" 'Unknown review engine for o/r'
}

# The login is looked up again for the footer, after the engine ran; failing
# there must not lose the review.
test_review_signature_survives_an_unknown_login() {
    review_setup
    local bin="$(mktmp)" real_gh="$(command -v gh)"
    printf '#!/bin/bash\nif [ "$*" = "api user --jq .login" ] && [ -e "%s/login-seen" ]; then exit 1; fi\n[ "$*" != "api user --jq .login" ] || touch "%s/login-seen"\nexec "%s" "$@"\n' "$bin" "$bin" "$real_gh" > "$bin/gh"
    chmod +x "$bin/gh"
    PATH="$bin:$PATH" bash "$REVIEW_SCRIPT" full o/r 7 command || fail review
    assert_one_review_comment
    assert_contains "$(cat "$FAKE_POSTS")" '🤖 This review was written by a PR review bot, not typed by hand.'
}

test_review_github_failure_does_not_publish_twice() {
    review_setup
    FAKE_GH_FAIL_MATCH='pr view' bash "$REVIEW_SCRIPT" full o/r 7 command && fail metadata_failure
    assert_one_review_comment
    assert_contains "$(cat "$FAKE_POSTS")" 'Review failed:'
    assert_not_contains "$(cat "$FAKE_LOG")" 'codex '
    : > "$FAKE_POSTS"
    FAKE_GH_POST_EXIT=1 bash "$REVIEW_SCRIPT" full o/r 7 command && fail post_failure
    assert_one_review_comment
    assert_eq '' "$(reviewed_get o/r 7)"
}

test_review_waits_for_tests_before_error_cleanup() {
    review_setup
    repos_set test_cmd "sleep 1; touch $ROOT/test-completed"
    FAKE_GH_FAIL_MATCH='/comments' bash "$REVIEW_SCRIPT" full o/r 7 command && fail context_failure
    [ -e "$ROOT/test-completed" ] || fail pending_tests
    assert_eq '' "$(ls -A "$WORK_DIR/wt")"
    assert_one_review_comment
}

test_review_reaction_failure_is_logged() {
    review_setup
    FAKE_GH_FAIL_MATCH=content=EYES bash "$REVIEW_SCRIPT" full o/r 7 command || fail reaction_failure
    assert_contains "$(cat "$STATE_DIR/poll.log")" 'Could not add reaction'
    assert_eq "$HEAD_SHA" "$(reviewed_get o/r 7)"
    FAKE_GH_FAIL_MATCH=removeReaction bash "$REVIEW_SCRIPT" full o/r 7 command || fail remove_failure
    assert_contains "$(cat "$STATE_DIR/poll.log")" 'Could not remove reaction'
}

test_review_empty_or_invalid_mcp_configuration() {
    review_setup
    export FAKE_CODEX_MCP_LIST='[]'
    run_with_timeout 10 bash "$REVIEW_SCRIPT" full o/r 7 command || fail empty_mcp
    assert_one_review_comment
    : > "$FAKE_LOG"
    : > "$FAKE_POSTS"
    FAKE_CODEX_MCP_LIST=invalid bash "$REVIEW_SCRIPT" full o/r 7 command && fail invalid_mcp
    assert_one_review_comment
    assert_not_contains "$(cat "$FAKE_LOG")" 'codex exec'
}

test_review_force_push_with_cached_old_sha_falls_back() {
    review_setup
    reviewed_set o/r 7 "$PRIOR_SHA"
    git -C "$FIXTURE_DIR/seed" checkout -qb rewritten "$BASE_SHA"
    printf 'rewritten change\n' >> "$FIXTURE_DIR/seed/file"
    git -C "$FIXTURE_DIR/seed" commit -qam rewritten
    local rewritten="$(git -C "$FIXTURE_DIR/seed" rev-parse HEAD)"
    git -C "$FIXTURE_DIR/seed" push -q --force origin HEAD:refs/pull/7/head
    git -C "$WORK_DIR/o/r" cat-file -e "$PRIOR_SHA^{commit}" || fail cached_sha
    bash "$REVIEW_SCRIPT" update o/r 7 command || fail force_push
    assert_eq 'No usable previous review — doing a full review.' "$(head -n 1 "$FAKE_POSTS")"
    assert_contains "$(cat "$FAKE_LOG.stdin")" 'Mode: full'
    assert_eq "$rewritten" "$(reviewed_get o/r 7)"
}

test_review_invalid_mode_posts_error_without_codex() {
    review_setup
    bash "$REVIEW_SCRIPT" invalid o/r 7 command && fail invalid_mode
    assert_one_review_comment
    assert_contains "$(cat "$FAKE_POSTS")" 'Review failed:'
    assert_not_contains "$(cat "$FAKE_LOG")" 'codex '
}

test_review_survives_a_short_github_outage() {
    review_setup
    export GH_RETRY_ATTEMPTS=4 GH_RETRY_DELAY=0 FAKE_GH_COUNTER="$(mktmp)/count"
    FAKE_GH_FAIL_FIRST=2 FAKE_GH_FLAKY_MATCH='pr comment' bash "$REVIEW_SCRIPT" full o/r 7 command || fail review
    assert_one_review_comment
    assert_eq "$HEAD_SHA" "$(reviewed_get o/r 7)"
}

# A failing Claude Code must end like a failing Codex: one error comment, the
# confused reaction, nothing recorded as reviewed, and the reason in the log.
test_review_claude_failures_are_reported() {
    review_setup
    repos_set engine claude
    local kind
    for kind in login-expired silent-exit; do
        : > "$FAKE_POSTS"
        : > "$FAKE_LOG"
        : > "$STATE_DIR/poll.log"
        case "$kind" in
            login-expired) printf 'Failed to authenticate: this login reached its time limit. Run `claude auth login` to sign in again.\n' > "$FAKE_CODEX_OUT" ;;
            silent-exit) : > "$FAKE_CODEX_OUT" ;;
        esac
        FAKE_CLAUDE_EXIT=1 bash "$REVIEW_SCRIPT" full o/r 7 command && fail "$kind"
        assert_one_review_comment
        assert_contains "$(cat "$FAKE_POSTS")" 'Review failed:'
        assert_contains "$(cat "$FAKE_LOG")" 'content=CONFUSED'
        assert_contains "$(cat "$STATE_DIR/poll.log")" "o/r#7: Review failed:"
        assert_eq '' "$(reviewed_get o/r 7)"
        assert_eq '' "$(ls -A "$WORK_DIR/wt")"
    done
    : > "$STATE_DIR/poll.log"
    printf 'Failed to authenticate: this login reached its time limit. Run `claude auth login` to sign in again.\n' > "$FAKE_CODEX_OUT"
    FAKE_CLAUDE_EXIT=1 bash "$REVIEW_SCRIPT" full o/r 7 command && fail again
    assert_contains "$(cat "$STATE_DIR/poll.log")" 'Engine failed for o/r: Failed to authenticate: this login reached its time limit.'
}

test_review_engine_failure_log_names_the_codex_error() {
    review_setup
    FAKE_CODEX_EXIT=1 bash "$REVIEW_SCRIPT" full o/r 7 command && fail codex_exit
    assert_contains "$(cat "$STATE_DIR/poll.log")" 'Engine failed for o/r:'
}
