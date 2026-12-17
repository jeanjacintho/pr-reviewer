effort_setup() {
    . "$PR_REVIEWER_ROOT/lib/common.sh"
    . "$PR_REVIEWER_ROOT/lib/repos.sh"
    EFFORT_TMP="$(mktmp)"
    STATE_DIR="$EFFORT_TMP"
    PR_REVIEWER_REPOS="$EFFORT_TMP/repos.json"
    printf '%s\n' '{"repos":[{"repo":"o/r","effort":"high"}]}' > "$PR_REVIEWER_REPOS"
    export PR_REVIEWER_REPOS STATE_DIR
    EFFORT_DIFF="$EFFORT_TMP/diff"
    printf '0123456789' > "$EFFORT_DIFF"
    unset REVIEW_KIND MODE DEEP_STAGE ADAPTIVE_EFFORT ADAPTIVE_EFFORT_BYTES DIFF_FILE
}

effort_value() {
    local out
    out="$(review_effort o/r 2>&1)" || fail "effort failed: $out"
    printf '%s\n' "$out"
}

test_review_effort_keeps_repo_effort_for_full_reviews() {
    effort_setup
    assert_eq high "$(effort_value)"
    REVIEW_KIND=review
    MODE=full
    DIFF_FILE="$EFFORT_DIFF"
    assert_eq high "$(effort_value)"
    REVIEW_KIND=review
    MODE=update
    DIFF_FILE="$EFFORT_TMP/missing"
    assert_eq high "$(effort_value)"
    unset REVIEW_KIND
    MODE=update
    DIFF_FILE="$EFFORT_DIFF"
    assert_eq high "$(effort_value)"
}

test_review_effort_uses_low_for_small_updates_memorize_and_intent() {
    effort_setup
    REVIEW_KIND=review
    MODE=update
    DIFF_FILE="$EFFORT_DIFF"
    assert_eq low "$(effort_value)"
    DIFF_FILE="$EFFORT_DIFF"
    ADAPTIVE_EFFORT_BYTES=5
    assert_eq high "$(effort_value)"
    ADAPTIVE_EFFORT_BYTES=12000
    REVIEW_KIND=memorize
    assert_eq low "$(effort_value)"
    REVIEW_KIND=review
    MODE=full
    DEEP_STAGE=intent
    assert_eq low "$(effort_value)"
}

test_review_effort_can_be_disabled() {
    effort_setup
    ADAPTIVE_EFFORT=0
    REVIEW_KIND=review
    MODE=update
    DIFF_FILE="$EFFORT_DIFF"
    assert_eq high "$(effort_value)"
    REVIEW_KIND=memorize
    assert_eq high "$(effort_value)"
    REVIEW_KIND=review
    MODE=full
    DEEP_STAGE=intent
    assert_eq high "$(effort_value)"
}
