context_setup() {
    CTX_TMP="$(mktmp)"
    CTX_WT="$CTX_TMP/wt"
    mkdir -p "$CTX_WT"
    git init -q "$CTX_WT"
    git -C "$CTX_WT" config user.email test@example.invalid
    git -C "$CTX_WT" config user.name Test
    printf 'one\nnewHelper();\nthree\n' > "$CTX_WT/app.js"
    printf 'oldHelper();\n' > "$CTX_WT/caller.js"
    printf 'other one\nother two\n' > "$CTX_WT/other.js"
    git -C "$CTX_WT" add .
    git -C "$CTX_WT" commit -qm base
    CTX_DIFF="$CTX_TMP/diff"
    printf 'diff --git a/app.js b/app.js\n--- a/app.js\n+++ b/app.js\n@@ -1,3 +1,3 @@\n-one\n+two\n-oldHelper();\n+newHelper();\n' > "$CTX_DIFF"
    CTX_PREV="$CTX_TMP/prev"
    printf 'Old finding at `other.js:2`.\n' > "$CTX_PREV"
    CTX_CHANGED="$CTX_TMP/changed"
    CTX_REFS="$CTX_TMP/refs"
    CTX_PL="$PR_REVIEWER_ROOT/lib/context.pl"
}

context_run() {
    perl "$CTX_PL" "$CTX_WT" "$CTX_DIFF" "$1" "$CTX_PREV" "$CTX_CHANGED" "$CTX_REFS"
}

test_context_pack_preloads_changed_files_and_references() {
    context_setup
    context_run full || fail context
    local changed="$(cat "$CTX_CHANGED")" refs="$(cat "$CTX_REFS")"
    assert_contains "$changed" '### app.js'
    assert_contains "$changed" '3| three'
    assert_not_contains "$changed" '### other.js'
    assert_contains "$refs" 'caller.js:1:oldHelper();'
    assert_contains "$refs" 'app.js:2:newHelper();'
}

test_context_pack_update_adds_files_cited_by_the_previous_review() {
    context_setup
    context_run update || fail context
    local changed="$(cat "$CTX_CHANGED")"
    assert_contains "$changed" '### app.js'
    assert_contains "$changed" '### other.js'
    assert_contains "$changed" '2| other two'
}
