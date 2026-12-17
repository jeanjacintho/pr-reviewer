tb_setup() {
    TB_TMP="$(mktmp)"
    TB_PL="$PR_REVIEWER_ROOT/lib/tool_budget.pl"
    TB_STATE="$TB_TMP/state"
    TB_SMALL="$TB_TMP/small"
    TB_BIG="$TB_TMP/big"
    printf 'read me\n' > "$TB_SMALL"
    printf '%0100d\n' 0 > "$TB_BIG"
}

tb_call() {
    local tool="$1" path="${2:-}" calls="${3:-8}" bytes="${4:-100000}"
    jq -n --arg tool "$tool" --arg path "$path" '{tool_name: $tool, tool_input: {file_path: $path}}' |
        perl "$TB_PL" "$TB_STATE" "$calls" "$bytes"
}

test_tool_budget_allows_until_the_call_limit() {
    tb_setup
    tb_call Read "$TB_SMALL" 2 100 || fail first
    assert_eq '1 8' "$(cat "$TB_STATE")"
    tb_call Read "$TB_SMALL" 2 100 || fail second
    assert_eq '2 16' "$(cat "$TB_STATE")"
    local out
    out="$(tb_call Read "$TB_SMALL" 2 100 2>&1)" && fail third_allowed
    assert_contains "$out" 'Read budget exhausted (2 calls)'
    assert_eq '3 16' "$(cat "$TB_STATE")"
}

test_tool_budget_limits_cumulative_bytes() {
    tb_setup
    tb_call Read "$TB_SMALL" 8 10 || fail first
    local out
    out="$(tb_call Read "$TB_SMALL" 8 10 2>&1)" && fail second_over
    assert_contains "$out" 'Read size budget exhausted (10 bytes)'
    assert_eq '2 8' "$(cat "$TB_STATE")"
}

test_tool_budget_denies_a_file_over_the_byte_budget() {
    tb_setup
    local out
    out="$(tb_call Read "$TB_BIG" 8 50 2>&1)" && fail big
    assert_contains "$out" 'Read size budget exhausted (50 bytes)'
    assert_eq '1 0' "$(cat "$TB_STATE")"
}

test_tool_budget_denies_other_tools() {
    tb_setup
    local out
    out="$(tb_call Grep '' 8 50 2>&1)" && fail grep
    assert_contains "$out" 'Only Read is available'
    assert_eq '1 0' "$(cat "$TB_STATE")"
}
