TOOL_BUDGET_PL="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/tool_budget.pl"

# Claude Code in print mode, read-only: --restricted drops shell, code and
# network tools and ignores user and project settings; only Read stays, under
# a per-review budget, and no tools at all for text-only tasks.
claude_text() {
    local repo="$1" seconds="$2" directory="$3" output="$4" prompt="$5" tools='Read' model effort raw="$4.raw" rc=0 settings="$4.settings.json"
    if [ "${6:-}" = text ]; then tools=''; fi
    model="$(repo_model "$repo")"
    effort="$(review_effort "$repo")"
    local args=(-p --restricted --tools "$tools" --permission-mode dontAsk --strict-mcp-config --disable-slash-commands --no-session-persistence --exclude-dynamic-system-prompt-sections --output-format json)
    if [ -n "$tools" ]; then
        claude_write_settings "$settings" "$output.tools"
        args+=( --settings "$settings" )
    fi
    if [ -n "$model" ]; then args+=( --model "$model" ); fi
    if [ -n "$effort" ]; then args+=( --effort "$effort" ); fi
    # A separate bash enters the directory, not a ( ) subshell: when a subshell
    # fails, only its own ERR trap runs and the review would end without a word.
    run_with_timeout "$seconds" bash -c 'cd "$1" && shift && exec "$@"' bash "$directory" claude "${args[@]}" < "$prompt" > "$raw" 2> "$output.log" || rc=$?
    claude_finish "$repo" "$model" "$effort" "$raw" "$output"
    rm -f "$raw"
    return "$rc"
}

# Writes the PreToolUse hook that enforces the Read call and byte budgets.
claude_write_settings() {
    local settings="$1" state="$2"
    jq -n --arg pl "$TOOL_BUDGET_PL" --arg state "$state" \
        --argjson calls "$CLAUDE_TOOL_CALLS" --argjson bytes "$CLAUDE_TOOL_BYTES" '
        {hooks: {PreToolUse: [{matcher: "Read", hooks: [{type: "command",
          command: ("perl " + ($pl | @sh) + " " + ($state | @sh) + " "
            + ($calls | tostring) + " " + ($bytes | tostring))}]}]}}' > "$settings"
}

# The JSON envelope carries both the review text and the usage numbers. A
# plain-text answer (older CLI or a fake) still works as a fallback.
claude_finish() {
    local repo="$1" model="$2" effort="$3" raw="$4" output="$5"
    if jq -er 'select(type == "object") | .result | strings' "$raw" > "$output" 2>/dev/null; then
        claude_record_usage "$repo" "$raw" "$model" "$effort"
    else
        cp "$raw" "$output"
    fi
}

# Records one line in state/usage.jsonl and a short line in poll.log when the
# engine reported token usage.
claude_record_usage() {
    local repo="$1" raw="$2" model="$3" effort="$4" record summary
    record="$(jq -c --arg at "$(date -u +%Y-%m-%dT%H:%M:%SZ)" --arg repo "$repo" --arg model "$model" --arg effort "$effort" '
        select(type == "object" and (.usage | type) == "object")
        | {at: $at, repo: $repo, engine: "claude", model: $model, effort: $effort,
           input_tokens: (.usage.input_tokens // 0),
           cache_creation_input_tokens: (.usage.cache_creation_input_tokens // 0),
           cache_read_input_tokens: (.usage.cache_read_input_tokens // 0),
           output_tokens: (.usage.output_tokens // 0),
           num_turns: (.num_turns // 0),
           duration_ms: (.duration_ms // 0),
           is_error: (.is_error // false),
           total_cost_usd: (.total_cost_usd // null)}' "$raw" 2>/dev/null)" || return 0
    if [ -z "$record" ]; then return; fi
    mkdir -p "$STATE_DIR"
    printf '%s\n' "$record" >> "$STATE_DIR/usage.jsonl"
    summary="$(printf '%s\n' "$record" | jq -r '"input=\(.input_tokens) cache_write=\(.cache_creation_input_tokens) cache_read=\(.cache_read_input_tokens) output=\(.output_tokens) turns=\(.num_turns)"')"
    log "Claude usage for $repo: $summary"
}
