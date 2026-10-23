# Ensure Homebrew (Apple Silicon) and user local binaries are available
# in non-interactive SSH sessions (required for mosh-server and remote-gui).
if [[ -d "/opt/homebrew/bin" ]]; then
    export PATH="/opt/homebrew/bin:/opt/homebrew/sbin:$PATH"
fi

export PATH="$HOME/.local/bin:$PATH"
