# Path to your Oh My Zsh installation.
export ZSH="$HOME/.oh-my-zsh"
# Path to FZF installation.
export FZF_BASE="$ZSH/plugins/fzf"

# Default Editor
if command -v nvim &>/dev/null; then
    export VISUAL=nvim
else
    export VISUAL=vim
fi
export EDITOR="$VISUAL"

export PATH="$HOME/.local/bin:$PATH"

# Set theme.
ZSH_THEME="mrdebator"

# Add plugins.
plugins=(
    git
    fzf
    zsh-autosuggestions
    zsh-completions
    zsh-syntax-highlighting
)

# Source oh-my-zsh.
source $ZSH/oh-my-zsh.sh

# History Optimizations
HISTSIZE=5000
HISTFILE=~/.zsh_history
SAVEHIST=$HISTSIZE
HIST_STAMPS="yyyy-mm-dd"

setopt appendhistory
setopt sharehistory
setopt hist_ignore_space
setopt hist_ignore_all_dups
setopt hist_save_no_dups
setopt hist_ignore_dups
setopt hist_find_no_dups

# Allow case-insensitive autocompletions.
zstyle ':completion:*' matcher-list 'm:{a-z}={A-Za-z}'
# Add color to autocompletions.
zstyle ':completion:*' list-colors "${(s.:.)LS_COLORS}"

# Shell Integrations
# Graceful fzf integration (supports modern fzf --zsh and legacy keybinding paths)
if command -v fzf &>/dev/null; then
    if fzf --zsh &>/dev/null; then
        source <(fzf --zsh)
    elif [[ -f /usr/share/doc/fzf/examples/key-bindings.zsh ]]; then
        source /usr/share/doc/fzf/examples/key-bindings.zsh
    elif [[ -f /usr/share/fzf/shell/key-bindings.zsh ]]; then
        source /usr/share/fzf/shell/key-bindings.zsh
    fi
fi

if command -v zoxide &>/dev/null; then
    eval "$(zoxide init zsh)"
fi

# Conditional delta pager (falls back cleanly to default pager if delta is absent)
if command -v delta &>/dev/null; then
    export GIT_PAGER="delta"
fi

# Aliases
if command -v bat &>/dev/null; then
    alias cat="$(command -v bat)"
elif command -v batcat &>/dev/null; then
    alias cat="$(command -v batcat)"
fi

if command -v difft &>/dev/null; then
    alias dft='git -c diff.external=difft diff'
fi

if command -v gh &>/dev/null; then
    prd() {
        if gh auth status >/dev/null 2>&1 && gh extension list 2>/dev/null | grep -q gh-dash; then
            gh dash "$@"
        else
            echo "gh-dash setup required:" >&2
            echo "  1. gh auth login" >&2
            echo "  2. gh extension install dlvhdr/gh-dash" >&2
            return 1
        fi
    }
fi

# Workstream & PR Helpers
# wt <name>: create an isolated git worktree or jj workspace for parallel agent work
wt() {
    local name="$1"
    if [[ -z "$name" ]]; then
        echo "Usage: wt <workstream-name>" >&2
        return 1
    fi

    # Check upward for .jj workspace first
    local d="$PWD"
    while [[ -n "$d" && "$d" != "/" ]]; do
        if [[ -d "$d/.jj" ]] && command -v jj &>/dev/null; then
            local repo_name="${d:t}"
            local target="$HOME/.local/share/spidey/worktrees/${repo_name}/${name}"
            mkdir -p "$(dirname "$target")"
            jj workspace add --name "$name" "$target" && cd "$target"
            return $?
        fi
        d="${d:h}"
    done

    local repo_root
    repo_root=$(git rev-parse --show-toplevel 2>/dev/null) || {
        echo "wt: not inside a git or jj repository" >&2
        return 1
    }
    local repo_name="${repo_root:t}"
    local target="$HOME/.local/share/spidey/worktrees/${repo_name}/${name}"
    mkdir -p "$(dirname "$target")"
    if [[ -d "$target" ]]; then
        cd "$target"
    else
        git worktree add -b "ws/${name}" "$target" 2>/dev/null || git worktree add "$target" "ws/${name}"
        cd "$target"
    fi
}

# ws / sw: semantic Tmux workstream switcher via spidey
ws() {
    if ! command -v spidey &>/dev/null; then
        echo "spidey binary not found. Run './setup.sh --target spidey'." >&2
        return 1
    fi
    if [[ -n "$TMUX" ]]; then
        spidey switch "$@"
    else
        spidey attach "$@"
    fi
}
alias sw='ws'

# pr-diff [base]: open Neovim Diffview in PR Review Mode against upstream default branch
pr-diff() {
    local base="${1:-}"
    if [[ -z "$base" ]]; then
        base=$(git symbolic-ref refs/remotes/origin/HEAD 2>/dev/null | sed 's@^refs/remotes/@@')
        if [[ -z "$base" ]]; then
            if git rev-parse --verify origin/main &>/dev/null; then
                base="origin/main"
            elif git rev-parse --verify origin/master &>/dev/null; then
                base="origin/master"
            else
                base="HEAD~1"
            fi
        fi
    fi
    nvim +"DiffviewOpen ${base}...HEAD --imply-local"
}

# Load optional machine-local spidey config before local overrides
if [[ -f "$HOME/.config/spidey/config.env" ]]; then
    source "$HOME/.config/spidey/config.env"
fi

# Load local aliases, tokens, or configs that shouldn't be in Git.
if [[ -f "$HOME/.zshrc.local" ]]; then
    source "$HOME/.zshrc.local"
fi

# Propagate custom SPIDEY_AGENT_CMD (if set in .zshrc.local) into Tmux global env for hooks
if [[ -n "$TMUX" && -n "$SPIDEY_AGENT_CMD" ]]; then
    tmux set-environment -g SPIDEY_AGENT_CMD "$SPIDEY_AGENT_CMD" 2>/dev/null || true
fi
