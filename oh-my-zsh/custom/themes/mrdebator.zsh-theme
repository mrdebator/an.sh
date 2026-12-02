# mrdebator.zsh-theme - A theme for ZSH
#
# Author: Ansh (mrdebator)
# URL: https://anshc.me/
#
# Large-Repo Prompt Architecture:
#   - Path A (jj repos): O(1) `jj log --ignore-working-copy` (~2-5ms, zero snapshot/lock contention)
#   - Path B (git repos): 2-stage gitstatus:
#       1) Instant (<1ms) `gitstatus_query -p PROMPT_FAST` so branch name NEVER disappears
#       2) Non-blocking async `PROMPT_ASYNC` (-s 1 -u 1 -c 1 -d 1 -m 100000) updating a
#          per-workdir cache with a 5s cooldown on mega-repos + `zle reset-prompt`

# --- Enable Zsh Features ---
autoload -Uz vcs_info
autoload -U add-zsh-hook
zmodload zsh/datetime 2>/dev/null || true
setopt prompt_subst

# --- Color Definitions ---
ROOT_ICON_COLOR=$FG[111]
MACHINE_NAME_COLOR=$FG[208]
PROMPT_SUCCESS_COLOR=$FG[103]
PROMPT_PROMPT=$FG[208]
GIT_DIRTY_COLOR=$FG[124]
GIT_CLEAN_COLOR=$FG[148]
GIT_PROMPT_INFO=$FG[148]
GIT_LOADING_COLOR=$FG[244]

# --- Per-Repo VCS Cache ---
typeset -gA _SPIDEY_VCS_CACHE
typeset -gA _SPIDEY_VCS_TS
typeset -gA _SPIDEY_VCS_LARGE
typeset -g  _MRDEBATOR_CURRENT_WORKDIR=""
typeset -g  _MRDEBATOR_CURRENT_BRANCH=""
typeset -g  _MRDEBATOR_PROMPT_LABEL=""

# =======================================================================
# GITSTATUS DAEMON INITIALIZATION (DUAL INSTANCES)
# =======================================================================
# Separate FAST (-p, index-free branch read) and ASYNC (background dirty check)
# instances respect gitstatus's single-inflight-request-per-name rule while
# short-circuiting after 1 dirty file (-s 1 -u 1 -c 1 -d 1) instead of scanning
# every file in massive monorepos.
if [[ -f "$ZSH_CUSTOM/plugins/gitstatus/gitstatus.plugin.zsh" ]]; then
    source "$ZSH_CUSTOM/plugins/gitstatus/gitstatus.plugin.zsh"
    gitstatus_start -s 1 -u 1 -c 1 -d 1 -m 100000 'PROMPT_FAST'
    gitstatus_start -s 1 -u 1 -c 1 -d 1 -m 100000 'PROMPT_ASYNC'
fi

# =======================================================================
# PROMPT RENDERING HELPERS
# =======================================================================

_mrdebator_render_prompt() {
    local git_info="$1"
    local user_host="%{$MACHINE_NAME_COLOR%}%n@%m%{$reset_color%}"
    local current_path="%{$PROMPT_SUCCESS_COLOR%}%~%{$reset_color%}"
    local first_line="${user_host} ${current_path}${git_info}"
    local second_line="%{$PROMPT_PROMPT%} ─ ᐅ %{$reset_color%} "

    PROMPT="${first_line}"$'\n'"${second_line}"
    RPROMPT=""
}

_mrdebator_find_jj_root() {
    local d="$PWD"
    while [[ -n "$d" && "$d" != "/" ]]; do
        if [[ -d "$d/.jj" ]]; then
            REPLY="$d"
            return 0
        fi
        d="${d:h}"
    done
    return 1
}

_mrdebator_compute_git_indicator() {
    local workdir="$VCS_STATUS_WORKDIR"
    [[ -z "$workdir" ]] && return 1

    if (( VCS_STATUS_HAS_UNSTAGED == -1 || VCS_STATUS_INDEX_SIZE > 50000 )); then
        _SPIDEY_VCS_LARGE[$workdir]=1
    fi

    local indicator=""
    if (( VCS_STATUS_HAS_CONFLICTED > 0 || VCS_STATUS_HAS_UNSTAGED > 0 || VCS_STATUS_HAS_UNTRACKED > 0 )); then
        indicator="%{$GIT_DIRTY_COLOR%}*%{$reset_color%}"
    elif (( VCS_STATUS_HAS_STAGED > 0 )); then
        indicator="%{$GIT_DIRTY_COLOR%}+%{$reset_color%}"
    elif (( VCS_STATUS_COMMITS_AHEAD > 0 )); then
        indicator="%{$GIT_DIRTY_COLOR%}↑%{$reset_color%}"
    elif (( VCS_STATUS_HAS_UNSTAGED == -1 )); then
        # Massive repo exceeded dirty_max_index_size: keep branch visible with subtle indicator
        indicator="%{$GIT_LOADING_COLOR%}~%{$reset_color%}"
    else
        indicator="%{$GIT_CLEAN_COLOR%}✔%{$reset_color%}"
    fi

    _SPIDEY_VCS_CACHE[$workdir]="$indicator"
    _SPIDEY_VCS_TS[$workdir]="${EPOCHSECONDS:-0}"
    REPLY="$indicator"
    return 0
}

_mrdebator_vcs_async_cb() {
    [[ "$VCS_STATUS_RESULT" == "ok-async" ]] || return

    _mrdebator_compute_git_indicator || return
    local workdir="$VCS_STATUS_WORKDIR"
    local indicator="$REPLY"

    # Refresh prompt in-place only if the user is still inside this workdir
    if [[ "$workdir" == "$_MRDEBATOR_CURRENT_WORKDIR" && -n "$_MRDEBATOR_CURRENT_BRANCH" ]]; then
        _MRDEBATOR_PROMPT_LABEL="${_MRDEBATOR_CURRENT_BRANCH//[%]/%%}"
        local git_info=" %{$GIT_PROMPT_INFO%} "'${_MRDEBATOR_PROMPT_LABEL}'"%{$reset_color%} ${indicator}"
        _mrdebator_render_prompt "$git_info"
        zle && zle reset-prompt
    fi
}

# =======================================================================
# PROMPT DEFINITION
# =======================================================================

build_prompt() {
    local git_info=""
    _MRDEBATOR_CURRENT_WORKDIR=""
    _MRDEBATOR_CURRENT_BRANCH=""
    _MRDEBATOR_PROMPT_LABEL=""

    # Path A: Jujutsu (jj) repository — O(1) metadata read, zero snapshot/lock contention
    if (( $+commands[jj] )) && _mrdebator_find_jj_root; then
        local jj_out
        jj_out=$(jj log --ignore-working-copy --no-graph --no-pager \
            -r '@ | roots(@:: & bookmarks()) | heads(::@- & bookmarks())' \
            -T 'if(current_working_copy, "SELF|", "BM|") ++
            change_id.shortest(8) ++ "|" ++ local_bookmarks.map(|b|b.name()).join(",") ++ "|" ++ if(conflict, "!", if(empty, "✔", "*")) ++ "\n"' \
            2>/dev/null)
        if [[ -n "$jj_out" ]]; then
            local kind cid bms sym change_id="" bookmarks="" fallback_bm="" state_sym="" label indicator
            while IFS='|' read -r kind cid bms sym; do
                if [[ "$kind" == "SELF" ]]; then
                    change_id="$cid"
                    bookmarks="$bms"
                    state_sym="$sym"
                elif [[ -z "$fallback_bm" && -n "$bms" ]]; then
                    fallback_bm="$bms"
                fi
            done <<< "$jj_out"
            [[ -z "$bookmarks" ]] && bookmarks="$fallback_bm"
            if [[ -n "$bookmarks" ]]; then
                label="${bookmarks} (${change_id})"
            else
                label="${change_id}"
            fi
            if [[ "$state_sym" == "✔" ]]; then
                indicator="%{$GIT_CLEAN_COLOR%}✔%{$reset_color%}"
            else
                indicator="%{$GIT_DIRTY_COLOR%}${state_sym}%{$reset_color%}"
            fi
            _MRDEBATOR_PROMPT_LABEL="${label//[%]/%%}"
            git_info=" %{$GIT_PROMPT_INFO%} "'${_MRDEBATOR_PROMPT_LABEL}'"%{$reset_color%} ${indicator}"
            _mrdebator_render_prompt "$git_info"
            return
        fi
    fi

    # Path B: Pure Git repository — 2-Stage Instant Branch + 50ms Sync Fast-Path / Cached Async
    if (( $+functions[gitstatus_query] )) && gitstatus_query -p 'PROMPT_FAST'; then
        if [[ "$VCS_STATUS_RESULT" == "ok-sync" ]]; then
            local workdir="$VCS_STATUS_WORKDIR"
            local branch="${VCS_STATUS_LOCAL_BRANCH}"
            if [[ -z "$branch" ]]; then
                branch="${VCS_STATUS_COMMIT:0:8}"
            fi

            _MRDEBATOR_CURRENT_WORKDIR="$workdir"
            _MRDEBATOR_CURRENT_BRANCH="$branch"

            # Dispatch dirty check: 50ms sync fast-path on normal repos avoids any `...` redraw,
            # while known mega-repos use 0ms timeout + 5s cooldown so prompt stays instant.
            local now="${EPOCHSECONDS:-0}"
            local last_ts="${_SPIDEY_VCS_TS[$workdir]:-0}"
            local is_large="${_SPIDEY_VCS_LARGE[$workdir]:-0}"
            local ttl=0
            local query_timeout=0.05
            if (( is_large )); then
                ttl=5
                query_timeout=0
            fi

            if (( ! ${_GITSTATUS_NUM_INFLIGHT_PROMPT_ASYNC:-0} )) && (( now - last_ts >= ttl )); then
                gitstatus_query -d "$PWD" -t "$query_timeout" -c _mrdebator_vcs_async_cb 'PROMPT_ASYNC' 2>/dev/null || true
                if [[ "$VCS_STATUS_RESULT" == "ok-sync" ]]; then
                    _mrdebator_compute_git_indicator || true
                fi
            fi

            local cached="${_SPIDEY_VCS_CACHE[$workdir]}"
            if [[ -z "$cached" ]]; then
                cached="%{$GIT_LOADING_COLOR%}...%{$reset_color%}"
            fi

            _MRDEBATOR_PROMPT_LABEL="${branch//[%]/%%}"
            git_info=" %{$GIT_PROMPT_INFO%} "'${_MRDEBATOR_PROMPT_LABEL}'"%{$reset_color%} ${cached}"
        fi
    fi

    _mrdebator_render_prompt "$git_info"
}

add-zsh-hook precmd build_prompt
