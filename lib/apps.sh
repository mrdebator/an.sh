#!/usr/bin/env bash

# ==============================================================================
#  lib/apps.sh - Application-Specific Installation Logic
# ==============================================================================

# Ensure dependencies are loaded
if [ -z "$(command -v log_info)" ]; then
    source "$(dirname "${BASH_SOURCE[0]}")/utils.sh"
    source "$(dirname "${BASH_SOURCE[0]}")/system.sh"
fi

# ------------------------------------------------------------------------------
#  Helper: GitHub AppImage Installer
# ------------------------------------------------------------------------------
# Arguments:
#   $1: App Name (e.g., "Obsidian")
#   $2: GitHub Repo (e.g., "obsidianmd/obsidian-releases")
#   $3: Search Pattern (e.g., "AppImage" or "x86_64.*AppImage")
install_github_appimage() {
    local app_name=$1
    local repo=$2
    local search_term=$3

    local app_dir="$HOME/Applications/$app_name"
    local bin_dir="$HOME/.local/bin"
    local version_file="$app_dir/version.txt"

    mkdir -p "$app_dir" "$bin_dir"

    log_info "Checking latest version for $app_name..."

    # 1. Get the latest release tag
    local latest_tag
    latest_tag=$(curl -s "https://api.github.com/repos/$repo/releases/latest" | grep '"tag_name":' | sed -E 's/.*"([^"]+)".*/\1/')

    if [[ -z "$latest_tag" ]]; then
        log_warning "Could not fetch release info for $app_name. Skipping."
        return
    fi

    # 2. Check installed version
    local current_version=""
    if [[ -f "$version_file" ]]; then
        current_version=$(cat "$version_file")
    fi

    if [[ "$current_version" == "$latest_tag" ]]; then
        log_success "$app_name is already up to date ($latest_tag)"
        return
    fi

    log_info "Updating $app_name ($current_version -> $latest_tag)..."

    # 3. Find the download URL
    local download_url
    download_url=$(curl -s "https://api.github.com/repos/$repo/releases/latest" |
        grep "browser_download_url" |
        grep -i "$search_term" |
        grep -v "arm64" |
        cut -d '"' -f 4 |
        head -n 1)

    if [[ -z "$download_url" ]]; then
        log_error "Could not find asset for $app_name matching '$search_term'"
        return
    fi

    # 4. Download and Install
    local filename="${app_name}.AppImage"

    # Clean old versions
    rm -f "$app_dir/"*.AppImage

    log_info "Downloading from $download_url..."
    wget -q --show-progress -O "$app_dir/$filename" "$download_url"
    chmod +x "$app_dir/$filename"

    # 5. Extract (to avoid FUSE issues) and Link
    # Note: We extract to 'binary' folder so the path is stable for .desktop files
    cd "$app_dir"
    ./"$filename" --appimage-extract >/dev/null
    rm -rf binary
    mv squashfs-root binary
    rm "$filename" # Delete the big AppImage file after extraction

    # Update Symlink for CLI access
    ln -sf "$app_dir/binary/AppRun" "$bin_dir/${app_name,,}"

    # Save Version
    echo "$latest_tag" >"$version_file"

    log_success "$app_name updated to $latest_tag"
}

# ------------------------------------------------------------------------------
#  Tasks: Core Tools (Wrappers)
# ------------------------------------------------------------------------------

install_zsh_plugin() {
    local repo=$1
    local name=$2
    local target_dir="${ZSH_CUSTOM:-$HOME/.oh-my-zsh/custom}/plugins/$name"

    if [[ ! -d "$target_dir" ]]; then
        log_info "Installing zsh plugin: $name..."
        # Clone quietly, depth 1 for speed
        git clone -q --depth=1 "$repo" "$target_dir"
    else
        log_info "Updating zsh plugin: $name..."
        # If the directory exists but isn't a valid git repo (interrupted clone), this catches it
        if [[ ! -d "$target_dir/.git" ]]; then
            log_warning "Corrupt plugin found at $target_dir. Reinstalling..."
            rm -r "$target_dir"
            git clone -q --depth=1 "$repo" "$target_dir"
        else
            # Gracefully pull updates. --ff-only prevents accidental merge commits if you modified files
            git -C "$target_dir" pull -q --ff-only || log_warning "Could not update $name (local changes?)"
        fi
    fi
}

task_zsh() {
    # 1. Install core zsh package
    sys_install "zsh"

    # 2. Install Oh My Zsh (Unattended)
    if [[ ! -d "$HOME/.oh-my-zsh" ]]; then
        log_info "Installing Oh My Zsh..."
        KEEP_ZSHRC="yes" RUNZSH=no sh -c "$(curl -fsSL https://raw.githubusercontent.com/ohmyzsh/ohmyzsh/master/tools/install.sh)" "" --unattended || true
    else
        log_success "Oh My Zsh is already installed"
    fi

    # 3. Install & Update Plugins
    install_zsh_plugin "https://github.com/zsh-users/zsh-autosuggestions" "zsh-autosuggestions"
    install_zsh_plugin "https://github.com/zsh-users/zsh-completions" "zsh-completions"
    install_zsh_plugin "https://github.com/zsh-users/zsh-syntax-highlighting" "zsh-syntax-highlighting"
    # Fast Git prompt daemon (Crucial for the new mrdebator theme)
    install_zsh_plugin "https://github.com/romkatv/gitstatus.git" "gitstatus"

    # 4. Set default shell
    if [[ "$SHELL" != "$(which zsh)" ]] && command -v zsh &>/dev/null; then
        log_info "Setting zsh as default shell..."
        sudo chsh -s "$(which zsh)" "$USER" || log_warning "Failed to set zsh as default. Run 'chsh -s $(which zsh)' manually."
    fi
}

# Essential tools
task_gcc() { sys_install "gcc"; }
task_curl() { sys_install "curl"; }
task_wget() { sys_install "wget"; }
task_git() { sys_install "git"; }
task_alacritty() { sys_install "alacritty"; }

# Development tools
task_tmux() {
    sys_install "tmux"

    local TMUX_PLUGIN_DIR="$HOME/.config/tmux/plugins/catppuccin/tmux"

    # Check if the directory exists AND is a valid git repository.
    if [[ ! -d "$TMUX_PLUGIN_DIR/.git" ]]; then
        log_info "Cloning Catppuccin tmux theme..."
        mkdir -p "$(dirname "$TMUX_PLUGIN_DIR")"

        # If the clone fails, log the error and return 0 to 'set -e' doesn't kill the script.
        if ! git clone -q https://github.com/catppuccin/tmux.git "$TMUX_PLUGIN_DIR"; then
            log_error "Failed to clone Catppuccin tmux theme. Skipping."
            return 0
        fi
    else
        log_info "Updating Catppuccin tmux theme..."

        # --ff-only prevents accidental merge commits if you locally modified the theme files.
        if ! git -C "$TMUX_PLUGIN_DIR" pull --ff-only; then
            log_error "Failed to update Catppuccin tmux theme. Skipping."
            return 0
        fi
    fi
}
task_fzf() { sys_install "fzf"; }
task_bat() { sys_install "bat"; }
task_stow() { sys_install "stow"; }
task_neovim() { sys_install "nvim" "neovim"; }
task_ripgrep() { sys_install "rg" "ripgrep"; }
task_zoxide() { sys_install "zoxide"; }
task_delta() { sys_install "delta" "git-delta"; }
task_difftastic() { sys_install "difft" "difftastic"; }
task_jj() { sys_install "jj" "jujutsu"; }
task_nushell() { sys_install "nu" "nushell"; }

task_gh() {
    sys_install "gh"
    if [[ "${PROFILE:-personal}" == "personal" ]] && command -v gh &>/dev/null; then
        if gh auth status &>/dev/null 2>&1; then
            if ! gh extension list 2>/dev/null | grep -q "gh-dash"; then
                log_info "Installing gh-dash extension..."
                gh extension install dlvhdr/gh-dash || log_warning "Could not install gh-dash (skipping)"
            fi
        fi
    fi
}

task_spidey() {
    local dotfiles_root
    dotfiles_root="$(get_script_dir)/.."
    local spidey_src="$dotfiles_root/cmd/spidey"

    if [[ ! -d "$spidey_src" ]]; then
        log_warning "cmd/spidey source directory not found yet; skipping build."
        return 0
    fi
    if ! command -v go &>/dev/null; then
        log_warning "Go toolchain not found; skipping spidey build."
        return 0
    fi

    mkdir -p "$HOME/.local/bin"
    log_info "Building static Go binary: spidey..."
    if (cd "$spidey_src" && CGO_ENABLED=0 go build -trimpath -ldflags="-s -w" -o "$HOME/.local/bin/spidey" .); then
        log_success "Built ~/.local/bin/spidey"
    else
        log_warning "Failed to build spidey (non-fatal)"
    fi
}

task_herdr() {
    # Personal profile only
    if [[ "${PROFILE:-personal}" == "work" ]]; then
        log_info "Skipping herdr installation (--work profile)."
        return 0
    fi

    if command -v herdr &>/dev/null; then
        log_success "herdr is already installed"
    elif [[ "$(get_os)" == "Darwin" ]]; then
        log_info "Installing herdr via Homebrew..."
        brew install herdr || log_warning "Failed to install herdr via brew (skipping)"
    else
        log_info "Installing herdr Linux release binary to ~/.local/bin/herdr..."
        local arch asset_pattern download_url
        arch="$(uname -m)"
        case "$arch" in
        x86_64) asset_pattern="linux-x86_64" ;;
        aarch64 | arm64) asset_pattern="linux-aarch64" ;;
        *)
            log_warning "Unsupported architecture for herdr: $arch (skipping)"
            return 0
            ;;
        esac

        download_url=$(curl -fsSL "https://api.github.com/repos/herdrdev/herdr/releases/latest" 2>/dev/null |
            grep "browser_download_url" |
            grep -i "$asset_pattern" |
            grep -v "\.sha256" |
            cut -d '"' -f 4 |
            head -n 1 || true)

        if [[ -z "$download_url" ]]; then
            log_warning "Could not resolve herdr release asset for $asset_pattern (skipping)."
            return 0
        fi

        mkdir -p "$HOME/.local/bin"
        local tmp_dir="/tmp/herdr_install"
        rm -rf "$tmp_dir" && mkdir -p "$tmp_dir"
        if curl -fsSL -o "$tmp_dir/herdr_asset" "$download_url"; then
            if [[ "$download_url" == *.tar.gz || "$download_url" == *.tgz ]]; then
                tar -xzf "$tmp_dir/herdr_asset" -C "$tmp_dir"
                local bin_path
                bin_path=$(find "$tmp_dir" -type f -name "herdr" | head -n 1)
                if [[ -n "$bin_path" ]]; then
                    install -m 0755 "$bin_path" "$HOME/.local/bin/herdr"
                    log_success "Installed ~/.local/bin/herdr"
                fi
            else
                install -m 0755 "$tmp_dir/herdr_asset" "$HOME/.local/bin/herdr"
                log_success "Installed ~/.local/bin/herdr"
            fi
        else
            log_warning "Failed to download herdr from $download_url (skipping)"
        fi
        rm -rf "$tmp_dir"
    fi

    if command -v herdr &>/dev/null; then
        log_info "Ensuring herdr antigravity-cli integration is installed..."
        herdr integration install antigravity-cli >/dev/null 2>&1 || true
    fi
}

# Neovim dependencies
task_node() { sys_install "node" "nodejs"; }

task_gvisor() {
    # Only install on Linux
    if [[ "$(get_os)" != "Linux" ]]; then
        log_info "Skipping gVisor installation (Linux only)."
        return 0
    fi

    log_info "Installing / updating gVisor (runsc)..."

    local ARCH=$(uname -m)
    local URL="https://storage.googleapis.com/gvisor/releases/release/latest/${ARCH}"
    local TMP_DIR="/tmp/gvisor_install"

    mkdir -p "$TMP_DIR"

    # Download runsc and its checksum, gracefully handling wget errors for set -e
    wget -q -O "$TMP_DIR/runsc" "${URL}/runsc" || {
        log_error "Failed to download runsc"
        rm -rf "$TMP_DIR"
        return 0
    }
    wget -q -O "$TMP_DIR/runsc.sha512" "${URL}/runsc.sha512" || {
        log_error "Failed to download runsc checksum"
        rm -rf "$TMP_DIR"
        return 0
    }

    # Verify checksum (subshell keeps the cd scoped, so it doesn't affect the parent script)
    if (cd "$TMP_DIR" && sha512sum -c runsc.sha512 >/dev/null 2>&1); then
        chmod a+rx runsc
        sudo mv runsc /usr/local/bin/ || {
            log_error "Failed to move runsc to /usr/local/bin"
            rm -rf "$TMP_DIR"
            return 0
        }

        # Configure Docker Daemon if Docker is installed
        if command -v docker &>/dev/null; then
            log_info "Configuring Docker daemon with runsc..."
            sudo /usr/local/bin/runsc install || log_error "Failed to install runsc to docker"
            sudo systemctl restart docker || log_error "Failed to restart docker"
        fi
        log_success "gVisor (runsc) installed and configured."
    else
        log_error "gVisor checksum verification failed. Skipping installation."
    fi

    rm -rf "$TMP_DIR"
}

task_antigravity() {
    if [[ "${PROFILE:-personal}" == "work" ]]; then
        log_info "Skipping Antigravity CLI installation (--work profile)."
    else
        log_info "Checking Antigravity CLI..."

        if command -v agy &>/dev/null; then
            log_info "Antigravity CLI is already installed. Checking for updates..."
            agy update || log_warning "Failed to update Antigravity CLI"
        else
            log_info "Installing Antigravity CLI..."
            if command -v curl &>/dev/null; then
                curl -fsSL https://antigravity.google/cli/install.sh | bash || {
                    log_error "Failed to install Antigravity CLI"
                    return 0
                }
            elif command -v wget &>/dev/null; then
                wget -qO- https://antigravity.google/cli/install.sh | bash || {
                    log_error "Failed to install Antigravity CLI"
                    return 0
                }
            else
                log_error "Neither curl nor wget found. Cannot install Antigravity CLI."
                return 1
            fi

            log_success "Antigravity CLI setup complete."
        fi
    fi

    if type stow_package &>/dev/null; then
        stow_package "antigravity" "$HOME" "--no-folding"
    fi
}

task_go() { sys_install "go" "golang"; }

# ------------------------------------------------------------------------------
#  Tasks: Complex Apps (Personal / Manual)
# ------------------------------------------------------------------------------

task_obsidian() {
    if [[ "$(get_os)" == "Darwin" ]]; then
        # macOS: Use Homebrew Cask
        # We check simply by seeing if the app exists in /Applications
        if [[ ! -d "/Applications/Obsidian.app" ]]; then
            log_info "Installing Obsidian (Cask)..."
            brew install --cask obsidian
        else
            log_success "Obsidian is already installed."
        fi
    else
        # Linux: Use AppImage
        install_github_appimage "Obsidian" "obsidianmd/obsidian-releases" "AppImage"
        # Ensure the .desktop file exists (we only need to create this once)
        local desktop_file="$HOME/.local/share/applications/obsidian.desktop"
        if [[ ! -f "$desktop_file" ]]; then
            log_info "Creating Obsidian launcher..."
            mkdir -p "$(dirname "$desktop_file")"

            # Download Icon
            wget -q -O "$HOME/Applications/Obsidian/icon.svg" "https://upload.wikimedia.org/wikipedia/commons/1/10/2023_Obsidian_logo.svg"

            cat <<EOF >"$desktop_file"
[Desktop Entry]
Name=Obsidian
Exec=$HOME/Applications/Obsidian/binary/AppRun
Icon=$HOME/Applications/Obsidian/icon.svg
Type=Application
Categories=Office;
Terminal=false
MimeType=x-scheme-handler/obsidian;
EOF
            update-desktop-database "$HOME/.local/share/applications" 2>/dev/null || true
        fi
    fi
}

task_ticktick() {
    # macOS: Simple Cask Install
    if [[ "$(get_os)" == "Darwin" ]]; then
        # macOS: Use Homebrew Cask
        # We check simply by seeing if the app exists in /Applications
        if [[ ! -d "/Applications/TickTick.app" ]]; then
            log_info "Installing TickTick (Cask)..."
            brew install --cask ticktick
        else
            log_success "TickTick is already installed."
        fi
        return
    fi

    # Linux: AppImage "Smart" Install
    local app_name="TickTick"
    local app_dir="$HOME/Applications/$app_name"
    local bin_dir="$HOME/.local/bin"
    local version_file="$app_dir/version.txt"

    local arch="x64"
    if [[ "$(uname -m)" == "arm64" ]]; then
        arch="arm64"
    fi

    local static_url="https://ticktick.com/static/getApp/download?type=linux_appimage_$arch"

    mkdir -p "$app_dir" "$bin_dir"

    log_info "Checking latest version for $app_name..."

    # Resolve the redirect URL to find the Version
    # Use cURL to follow redirects (-L) but discard the body (-o /dev/null)
    # and print only the final effective URL (-w %{url_effective})
    local final_url
    final_url=$(curl -Ls -o /dev/null -w %{url_effective} "$static_url")

    # Example URL: https://.../ticktick-8.0.0-x86_64.AppImage
    # Strip the prefix and suffice to get "8.0.0"
    local latest_version
    latest_version=$(echo "$final_url" | sed -E 's/.*ticktick-([0-9.]+)-x86_64.*/\1/')

    if [[ -z "$latest_version" ]]; then
        log_error "Could not detect TickTick version from URL. Skipping."
        return
    fi

    # Check if we already have this version
    local current_version="Not Installed"
    if [[ -f "$version_file" ]]; then
        current_version=$(cat "$version_file")
    fi

    if [[ "$current_version" == "$latest_version" ]]; then
        log_success "$app_name is already up to date ($latest_version)"
        return
    fi

    # Download and install
    log_info "$app_name ($current_version -> $latest_version)..."

    # Clean up old AppImages
    rm -f "$app_dir"*.AppImage

    local filename="ticktick-$latest_version.AppImage"

    # Download from the resolved URL
    wget -q --show-progress -O "$app_dir/$filename" "$final_url"
    chmod +x "$app_dir/$filename"

    # Extract for stability (recommended for FUSE-less systems)
    cd "$app_dir"
    ./"$filename" --appimage-extract >/dev/null
    rm -rf binary
    mv squashfs-root binary
    rm "$filename"

    # Link binary to path
    ln -sf "$app_dir/binary/AppRun" "$bin_dir/ticktick"

    # Create desktop entry
    local desktop_file="$HOME/.local/share/applications/ticktick.desktop"

    log_info "Updating desktop entry..."
    mkdir -p "$(dirname "$desktop_file")"

    # Grab a high-res icon (TickTick doesn't have a clean SVG url)
    wget -q -O "$app_dir/icon.png" "https://upload.wikimedia.org/wikipedia/commons/6/68/Font_Awesome_5_solid_tasks.svg"

    cat <<EOF >"$desktop_file"
[Desktop Entry]
Name=TickTick
Exec=$bin_dir/ticktick
Icon=$app_dir/icon.png
Type=Application
Categories=Office;
Terminal=false
StartupWMClass=ticktick
EOF

    update-desktop-database "$HOME/.local/share/applications" 2>/dev/null || true

    # Save Version
    echo "$latest_version" >"$version_file"
    log_success "$app_name updated to $latest_version"
}

task_chrome() {
    if [[ "$(get_os)" == "Darwin" ]]; then
        # macOS: Use Homebrew Cask
        # We check simply by seeing if the app exists in /Applications
        if [[ ! -d "/Applications/Google Chrome.app" ]]; then
            log_info "Installing Google Chrome (Cask)..."
            brew install --cask google-chrome
        else
            log_success "Google Chrome is already installed."
        fi
    elif [[ "$(detect_package_manager)" == "dnf" ]]; then
        sys_enable_fedora_repos
        sys_install "google-chrome-stable"
    else
        log_warning "Chrome install logic only implemented for MacOS and Fedora (dnf) currently."
    fi
}

task_docker() {
    if [[ "$(get_os)" == "Darwin" ]]; then
        if [[ ! -d "/Applications/Docker.app" ]]; then
            log_info "Installing Docker (Cask)..."
            brew install --cask docker
        else
            log_success "Docker is already installed."
        fi
    else
        # Linux: DNF Logic
        if command -v docker &>/dev/null; then
            log_success "Docker is already installed"
            return
        fi

        log_info "Installing Docker..."
        if [[ "$(detect_package_manager)" == "dnf" ]]; then
            sudo dnf -y install dnf-plugins-core

            log_info "Adding Docker repository..."
            sudo curl -fsSL -o /etc/yum.repos.d/docker-ce.repo https://download.docker.com/linux/fedora/docker-ce.repo

            sys_install "docker-ce"
            sys_install "docker-ce-cli"
            sys_install "containerd.io"
            sys_install "docker-buildx-plugin"
            sys_install "docker-compose-plugin"

            # Enable service
            sudo systemctl enable --now docker

            # Add user to group
            sudo usermod -aG docker $USER || true
            log_warning "Docker installed. You must LOGOUT and LOGIN for group permissions to take effect."
        else
            log_warning "Docker install skipped (Logic only for DNF currently)"
        fi
    fi
}

task_gcm() {
    # --- macOS Logic ---
    if [[ "$(get_os)" == "Darwin" ]]; then
        if command -v git-credential-manager &>/dev/null; then
            log_success "GCM is already installed."
        else
            log_info "Installing GCM (Cask)..."
            brew install --cask git-credential-manager
            # Mac automatically configures itself to use Keychain; no extra config needed.
        fi
        return
    fi

    # --- Linux Logic ---
    if command -v git-credential-manager &>/dev/null; then
        log_success "Git Credential Manager is already installed"
        return
    fi

    log_info "Installing Git Credential Manager..."

    local gcm_repo="git-ecosystem/git-credential-manager"
    local download_url
    download_url=$(curl -s "https://api.github.com/repos/$gcm_repo/releases/latest" |
        grep "browser_download_url" |
        grep "linux_x64.*tar.gz" |
        cut -d '"' -f 4 |
        head -n 1)

    if [[ -z "$download_url" ]]; then
        log_error "Could not find GCM download url"
        return
    fi

    local tmp_dir="/tmp/gcm_install"
    mkdir -p "$tmp_dir"
    wget -q -O "$tmp_dir/gcm.tar.gz" "$download_url"

    sudo tar -xvf "$tmp_dir/gcm.tar.gz" -C /usr/local/bin git-credential-manager >/dev/null
    sudo chmod +x /usr/local/bin/git-credential-manager

    # Configure Git (Linux Only)
    git-credential-manager configure
    git config --global credential.credentialStore secretservice

    # Cleanup
    rm -rf "$tmp_dir"

    log_success "GCM Installed and Configured!"
}

task_qflipper() {
    if [[ "$(get_os)" == "Darwin" ]]; then
        if [[ ! -d "/Applications/qFlipper.app" ]]; then
            brew install --cask qflipper
        fi
    else
        # Found in Fedora repos, fallback to AppImage if not on Fedora/DNF
        if [[ "$(detect_package_manager)" == "dnf" ]]; then
            sys_install "qflipper"
        else
            install_github_appimage "qFlipper" "flipperdevices/qFlipper" "x86_64.*AppImage"
        fi
    fi
}

task_fonts() {
    # Determine the correct font directory based on OS
    local font_dir
    if [[ "$(get_os)" == "Darwin" ]]; then
        font_dir="$HOME/Library/Fonts"
    else
        font_dir="$HOME/.local/share/fonts"
    fi

    if [[ ! -f "$font_dir/JetBrainsMonoNerdFont-Regular.ttf" ]]; then
        log_info "Installing Nerd Fonts to $font_dir..."
        mkdir -p "$font_dir"
        local tmp_zip="/tmp/nerdfont.zip"

        # Use curl on Mac if wget isn't there, or just stick to wget if you installed it via brew
        if command -v wget &>/dev/null; then
            wget -q -O "$tmp_zip" "https://github.com/ryanoasis/nerd-fonts/releases/download/v3.1.1/JetBrainsMono.zip"
        else
            curl -fsSL -o "$tmp_zip" "https://github.com/ryanoasis/nerd-fonts/releases/download/v3.1.1/JetBrainsMono.zip"
        fi

        unzip -q -o "$tmp_zip" -d "$font_dir"
        rm "$tmp_zip"

        # Update cache (Linux only)
        if [[ "$(get_os)" == "Linux" ]]; then
            fc-cache -fv >/dev/null
        fi

        log_success "Fonts installed"
    else
        log_success "Fonts already installed"
    fi
}

# ------------------------------------------------------------------------------
#  Tasks: Remote Access & Headless GUI Streaming
# ------------------------------------------------------------------------------

task_mosh() {
    sys_install "mosh"
}

task_tailscale() {
    if [[ "$(get_os)" == "Darwin" ]]; then
        if [[ ! -d "/Applications/Tailscale.app" ]]; then
            log_info "Installing Tailscale (Cask)..."
            brew install --cask tailscale
        else
            log_success "Tailscale is already installed."
        fi
    else
        if command -v tailscale &>/dev/null; then
            log_success "Tailscale is already installed."
        else
            log_info "Installing Tailscale..."
            sys_install "tailscale"
        fi

        if command -v systemctl &>/dev/null; then
            sudo systemctl enable --now tailscaled || log_warning "Could not enable tailscaled service."
        fi
    fi
}

task_betterdisplay() {
    if [[ "$(get_os)" != "Darwin" ]]; then
        log_info "Skipping BetterDisplay installation (macOS only)."
        return 0
    fi

    if [[ ! -d "/Applications/BetterDisplay.app" ]]; then
        log_info "Installing BetterDisplay (Cask)..."
        brew install --cask betterdisplay
    else
        log_success "BetterDisplay is already installed."
    fi
}

task_sunshine() {
    if [[ "$(get_os)" != "Darwin" ]]; then
        log_info "Skipping Sunshine installation (macOS host only)."
        return 0
    fi

    if command -v sunshine &>/dev/null; then
        log_success "Sunshine is already installed."
    else
        log_info "Installing Sunshine from LizardByte tap (with formula-scoped trust)..."
        brew tap LizardByte/homebrew
        brew trust --formula LizardByte/homebrew/sunshine 2>/dev/null || brew trust LizardByte/homebrew
        brew install LizardByte/homebrew/sunshine
    fi

    mkdir -p "$HOME/.config/sunshine"
}

task_moonlight() {
    if [[ "$(get_os)" != "Linux" ]] || [[ "$(detect_package_manager)" != "dnf" ]]; then
        log_info "Skipping Moonlight installation (Fedora Flatpak only)."
        return 0
    fi

    if ! command -v flatpak &>/dev/null; then
        log_info "Installing Flatpak..."
        sys_install "flatpak"
    fi

    flatpak remote-add --if-not-exists flathub https://dl.flathub.org/repo/flathub.flatpakrepo

    if flatpak info com.moonlight_stream.Moonlight &>/dev/null; then
        log_success "Moonlight (Flatpak) is already installed."
    else
        log_info "Installing Moonlight via Flatpak..."
        flatpak install -y --noninteractive flathub com.moonlight_stream.Moonlight
        log_success "Moonlight installed."
    fi
}

task_scripts() {
    local dotfiles_root
    dotfiles_root="$(get_script_dir)/.."
    chmod +x "$dotfiles_root/scripts/.local/bin/"* 2>/dev/null || true
    stow_package "scripts" "$HOME" "--no-folding"
    if [[ "$(get_os)" == "Darwin" ]]; then
        stow_package "macos"
    fi
}
