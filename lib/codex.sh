codex_safety() {
    local directory="$1" project_key feature servers
    project_key="$(printf '%s' "$directory" | jq -Rs .)"
    CODEX_SAFETY_ARGS=(-c project_doc_max_bytes=0 -c 'web_search="disabled"' -c 'approval_policy="never"' -c "projects={$project_key={trust_level=\"untrusted\"}}")
    for feature in apps plugins hooks browser_use browser_use_external image_generation multi_agent multi_agent_v2; do
        CODEX_SAFETY_ARGS+=( --disable "$feature" )
    done
    # Keep quoted names inside a TOML value; CLI override paths split on dots.
    servers="$(run_with_timeout 30 codex "${CODEX_SAFETY_ARGS[@]}" -C "$directory" mcp list --json < /dev/null | jq -r 'map((.name | tojson) + "={enabled=false}") | join(",")')" || return 1
    CODEX_SAFETY_ARGS+=( -c "mcp_servers={$servers}" )
}

codex_text() {
    local repo="$1" seconds="$2" directory="$3" output="$4" prompt="$5" model effort
    model="$(repo_model "$repo")"
    model="${model:-$CODEX_MODEL}"
    effort="$(review_effort "$repo")"
    codex_safety "$directory" || return 1
    local args=(exec --sandbox read-only -C "$directory" --output-last-message "$output")
    args+=( "${CODEX_SAFETY_ARGS[@]}" )
    if [ "${6:-}" = text ]; then args+=( --skip-git-repo-check --disable shell_tool --disable view_image ); fi
    if [ -n "$model" ]; then args+=( -m "$model" ); fi
    if [ -n "$effort" ]; then args+=( -c "model_reasoning_effort=\"$effort\"" ); fi
    run_with_timeout "$seconds" codex "${args[@]}" - < "$prompt" > "$output.log" 2>&1
}
