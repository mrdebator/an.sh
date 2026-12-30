# mrdebator.zsh-theme - A theme for ZSH
#
# Author: Ansh (mrdebator)
# URL: https://anshc.me/
#
# Large-Repo Prompt Architecture:
#   - Path A (jj repos): O(1) `jj log --ignore-working-copy` (~25ms, zero snapshot/lock contention)
#       + optional `gitstatus` check when `@` is empty so unsnapshotted disk edits light up `*`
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
typeset -gA _SPIDEY_VCS_DISK_DIRTY
typeset -gA _SPIDEY_VCS_TS
typeset -gA _SPIDEY_VCS_LARGE
typeset -g  _MRDEBATOR_CURRENT_WORKDIR=""
typeset -g  _MRDEBATOR_CURRENT_BRANCH=""
typeset -g  _MRDEBATOR_PROMPT_LABEL=""
typeset -g  _MRDEBATOR_JJ_BASE_SYM=""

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

_mrdebator_format_sym() {
    local sym="$1"
    if [[ "$sym" == "✔" ]]; then
        REPLY="%{$GIT_CLEAN_COLOR%}✔%{$reset_color%}"
    else
        REPLY="%{$GIT_DIRTY_COLOR%}${sym}%{$reset_color%}"
    fi
}

_mrdebator_git_porcelain_sym() {
    local repo_root="$1"
    REPLY=""
    local idx="$repo_root/.git/index"
    if [[ -f "$idx" ]] && (( $(wc -c < "$idx" 2>/dev/null || echo 0) > 2097152 )); then
        return 1
    fi
    local line has_staged=0
    while IFS= read -r line; do
        [[ -z "$line" ]] && continue
        if [[ "${line[1,2]}" == "??" || "${line[2]}" != " " ]]; then
            REPLY="*"
            return 0
        fi
        if [[ "${line[1]}" != " " ]]; then
            has_staged=1
        fi
    done < <(GIT_OPTIONAL_LOCKS=0 git -C "$repo_root" status --porcelain 2>/dev/null)
    (( has_staged )) && REPLY="+"
    return 0
}

_mrdebator_compute_git_indicator() {
    local workdir="$VCS_STATUS_WORKDIR"
    [[ -z "$workdir" ]] && return 1

    if (( VCS_STATUS_HAS_UNSTAGED == -1 || VCS_STATUS_INDEX_SIZE > 50000 )); then
        _SPIDEY_VCS_LARGE[$workdir]=1
    fi

    local disk_sym=""
    if (( VCS_STATUS_HAS_CONFLICTED > 0 || VCS_STATUS_HAS_UNSTAGED > 0 || VCS_STATUS_HAS_UNTRACKED > 0 )); then
        disk_sym="*"
    elif (( VCS_STATUS_HAS_STAGED > 0 )); then
        disk_sym="+"
    fi
    _SPIDEY_VCS_DISK_DIRTY[$workdir]="$disk_sym"

    local indicator=""
    if [[ -n "$disk_sym" ]]; then
        indicator="%{$GIT_DIRTY_COLOR%}${disk_sym}%{$reset_color%}"
    elif [[ -n "$_MRDEBATOR_JJ_BASE_SYM" ]]; then
        # In colocated jj, Git HEAD is detached (VCS_STATUS_COMMITS_AHEAD == 0),
        # so defer to jj's live ahead (`↑`) / clean (`✔`) state when disk is clean.
        _mrdebator_format_sym "$_MRDEBATOR_JJ_BASE_SYM"
        indicator="$REPLY"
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
    _MRDEBATOR_JJ_BASE_SYM=""

    # Path A: Jujutsu (jj) repository — O(1) metadata read, zero snapshot/lock contention
    if (( $+commands[jj] )) && _mrdebator_find_jj_root; then
        local jj_root="$REPLY"
        local jj_out
        jj_out=$(jj log --ignore-working-copy --no-graph --no-pager \
            -r '@ | roots(@:: & bookmarks()) | heads(::@- & bookmarks()) | heads(remote_bookmarks(remote=~exact:"git")) | heads((::@- ~ ::remote_bookmarks(remote=~exact:"git")) & ~empty())' \
            -T 'if(current_working_copy, "SELF", "OTHER") ++ "|" ++ change_id.shortest(8) ++ "|" ++ if(self.contained_in("@:: | ::@-"), local_bookmarks.map(|b|b.name()).join(","), "") ++ "|" ++ if(remote_bookmarks.filter(|b| b.remote() != "git"), "REM", "") ++ "|" ++ if(!empty && self.contained_in("::@-") && !self.contained_in("::remote_bookmarks(remote=~exact:\"git\")"), "AHEAD", "") ++ "|" ++ if(conflict, "!", if(empty, "✔", "*")) ++ "\n"' \
            2>/dev/null)
        if [[ -n "$jj_out" ]]; then
            local kind cid bms rem ahead sym change_id="" bookmarks="" fallback_bm="" state_sym=""
            local has_remote=0 has_ahead=0 label indicator
            while IFS='|' read -r kind cid bms rem ahead sym; do
                if [[ "$kind" == "SELF" ]]; then
                    change_id="$cid"
                    bookmarks="$bms"
                    state_sym="$sym"
                elif [[ -z "$fallback_bm" && -n "$bms" ]]; then
                    fallback_bm="$bms"
                fi
                [[ "$rem" == "REM" ]] && has_remote=1
                [[ "$ahead" == "AHEAD" ]] && has_ahead=1
            done <<< "$jj_out"

            [[ -z "$bookmarks" ]] && bookmarks="$fallback_bm"
            if [[ -n "$bookmarks" ]]; then
                label="${bookmarks} (${change_id})"
            else
                label="${change_id}"
            fi

            # Priority: Conflict (!) > Dirty @ (*) > Unsnapshotted disk (* / +) > Unpushed (↑) > Clean (✔)
            if [[ "$state_sym" == "✔" ]] && (( has_remote && has_ahead )); then
                state_sym="↑"
            fi

            if [[ "$state_sym" != "!" && "$state_sym" != "*" && -e "$jj_root/.git" ]]; then
                local used_gitstatus=0
                if (( $+functions[gitstatus_query] )); then
                    _MRDEBATOR_CURRENT_WORKDIR="$jj_root"
                    _MRDEBATOR_CURRENT_BRANCH="$label"
                    _MRDEBATOR_JJ_BASE_SYM="$state_sym"

                    local now="${EPOCHSECONDS:-0}"
                    local last_ts="${_SPIDEY_VCS_TS[$jj_root]:-0}"
                    local is_large="${_SPIDEY_VCS_LARGE[$jj_root]:-0}"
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
                            used_gitstatus=1
                        elif [[ "$VCS_STATUS_RESULT" == "ok-async" ]]; then
                            used_gitstatus=1
                        fi
                    else
                        used_gitstatus=1
                    fi
                fi

                if (( used_gitstatus )); then
                    local disk_dirty="${_SPIDEY_VCS_DISK_DIRTY[$jj_root]}"
                    [[ -n "$disk_dirty" ]] && state_sym="$disk_dirty"
                elif _mrdebator_git_porcelain_sym "$jj_root" && [[ -n "$REPLY" ]]; then
                    state_sym="$REPLY"
                fi
            fi

            _mrdebator_format_sym "$state_sym"
            indicator="$REPLY"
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
