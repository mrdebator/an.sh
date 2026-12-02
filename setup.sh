#!/usr/bin/env bash

# ==============================================================================
#  setup.sh - Modular Dotfiles Orchestrator
# ==============================================================================

set -e

# 1. Source Libraries
# ------------------------------------------------------------------------------
SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
source "$SCRIPT_DIR/lib/utils.sh"
source "$SCRIPT_DIR/lib/system.sh"
source "$SCRIPT_DIR/lib/apps.sh"
source "$SCRIPT_DIR/lib/stow.sh"

# 2. Configuration Manifests
# ------------------------------------------------------------------------------

# Installed on ALL machines
APPS_COMMON=(
    "git"
    "zsh"
    "gcc"
    "neovim"
    "tmux"
    "mosh"
    "fzf"
    "bat"
    "stow"
    "fonts"
    "curl"
    "wget"
    "alacritty"
    "ripgrep"
    "node"
    "go"
    "zoxide"
    "delta"
    "difftastic"
    "jj"
    "nushell"
    "gh"
    "spidey"
)

# Installed ONLY on Personal machines
APPS_PERSONAL=(
    "obsidian"
    "ticktick"
    "qflipper"
    "docker"
    "chrome"
    "gcm"
    "gvisor"
    "antigravity"
    "tailscale"
    "betterdisplay"
    "sunshine"
    "moonlight"
    "herdr"
)

# Installed ONLY on Work machines
APPS_WORK=(
    # Add work-specific tools here
)

# 3. Argument Parsing
# ------------------------------------------------------------------------------
PROFILE="personal"
TARGET="all"

while [[ "$#" -gt 0 ]]; do
    case $1 in
    --work) PROFILE="work" ;;
    --personal) PROFILE="personal" ;;
    --target)
        TARGET="$2"
        shift
        ;;
    *)
        log_error "Unknown parameter: $1"
        exit 1
        ;;
    esac
    shift
done

log_info "Initializing setup for profile: [ $PROFILE ]"

# 4. Build Execution List
# ------------------------------------------------------------------------------
INSTALL_LIST=("${APPS_COMMON[@]}")

if [[ "$PROFILE" == "personal" ]]; then
    INSTALL_LIST+=("${APPS_PERSONAL[@]}")
elif [[ "$PROFILE" == "work" ]]; then
    INSTALL_LIST+=("${APPS_WORK[@]}")
fi

# 5. Dispatcher Logic
# ------------------------------------------------------------------------------
run_task() {
    local task_name=$1
    local function_name="task_${task_name}"

    if type "$function_name" &>/dev/null; then
        log_info ":: Processing task: $task_name"
        "$function_name"
    else
        log_error "Task definition not found: $function_name"
    fi
}

# 6. Main Execution
# ------------------------------------------------------------------------------

# A. System Updates
sys_update

# B. Run App Tasks
if [[ "$TARGET" != "all" ]]; then
    log_warning "Manual override: Running single target [$TARGET]"
    run_task "$TARGET"
else
    for app in "${INSTALL_LIST[@]}"; do
        run_task "$app"
    done
fi

# C. Stow Dotfiles
# Only run stow if we are doing a full install (TARGET == "all")
if [[ "$TARGET" == "all" ]]; then
    log_info ":: Stowing Dotfiles..."

    # Ensure utility scripts are executable before stowing
    chmod +x "$SCRIPT_DIR/scripts/.local/bin/"* 2>/dev/null || true

    # Common CLI packages stowed on both --personal and --work
    STOW_PACKAGES=(
        "alacritty"
        "nvim"
        "tmux"
        "vim"
        "zsh"
        "git"
    )
    if [[ "$PROFILE" == "personal" ]]; then
        if [[ -d "$SCRIPT_DIR/herdr" ]]; then
            STOW_PACKAGES+=("herdr")
        fi
        if [[ "$(get_os)" == "Darwin" ]]; then
            STOW_PACKAGES+=("macos")
        fi
    fi
    stow_list "${STOW_PACKAGES[@]}"

    # Auto-stow custom Oh My Zsh theme
    if [[ -d "$HOME/.oh-my-zsh" ]]; then
        stow_package "oh-my-zsh" "$HOME/.oh-my-zsh"
    fi

    # Stow with --no-folding so ~/.local/bin and ~/.gemini/config/plugins remain real dirs
    stow_package "scripts" "$HOME" "--no-folding"
    if [[ -d "$SCRIPT_DIR/antigravity" ]]; then
        stow_package "antigravity" "$HOME" "--no-folding"
    fi
    # Profile-specific stowing (if they exist)
    if [[ -d "$SCRIPT_DIR/profiles/$PROFILE" ]]; then
        log_info ":: Applying $PROFILE profile overrides..."
        stow --restow --target="$HOME" --dir="$SCRIPT_DIR/profiles" "$PROFILE"
    fi
fi

# D. Post-Install Hygiene
log_success "Setup Complete!"
echo ""
echo "Next Steps:"
echo "  1. Restart your shell: exec zsh"
echo "  2. Open Neovim to install/update plugins"
echo ""
