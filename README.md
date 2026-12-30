# an.sh - Agent-Native Dotfiles & Development Environment (v2 "Spidey Edition")

**Author**: Ansh ([@mrdebator](https://github.com/mrdebator))
**Website**: [anshc.me](https://anshc.me)

> A professor once joked that my name is technically the 'an' shell, hence the repository name.

This repository contains my dotfiles, zero-telemetry agent tooling, and automated setup scripts across personal workstations (`--personal`) and work/remote SSH environments (`--work`).

## Features

* **GNU Stow Architecture (`--personal` & `--work`)**: Packages are organized cleanly and symlinked via GNU Stow (`--no-folding` for `scripts` and `antigravity` so `~/.local/bin` and `~/.gemini/config` subdirectories stay real directories while syncing global `AGENTS.md`, `jj-stack-review` skill, and `spidey` plugin hooks). Core terminal & CLI packages (`alacritty`, `nvim`, `tmux`, `zsh`, `git`, Nerd Fonts, `spidey`) are shared across both profiles, while `--work` skips consumer desktop/streaming apps and relies strictly on the system package manager + local Go build.
* **Symmetric Split-Multiplexer Setup (Identical `Ctrl+a` Keybindings)**:
  * **Desktop (`--personal`)**: Air-gapped **Herdr** (`version_check = false`, `manifest_check = false`) with a scrollable vertical `Workspaces -> Tabs` sidebar (`Ctrl+a b` hides it cleanly), native `antigravity-cli` session tracking/resume, and built-in drag-to-copy + centered clipboard toast.
  * **Headless / SSH (`--work` & universal fallback)**: Compact **Tmux** paired with **`spidey`** (`cmd/spidey`), a zero-dependency, zero-network static Go binary (`CGO_ENABLED=0`) that tracks Antigravity CLI conversation IDs via native lifecycle hooks, provides `Ctrl+a Space` semantic `fzf` switching, and lazily runs `--resume <id>` on window focus after reboots. Set `SPIDEY_AGENT_CMD` in `~/.zshrc.local` to customize the CLI command on any machine.
* **Zero-Script OSC 52 Copy-on-Select**: Unified across Alacritty (`save_to_clipboard` + `osc52` + Catppuccin Mocha), Herdr, Tmux (`load-buffer -w` for local terminals and OSC 52-capable SSH terminals), and Neovim 0.10+ OSC 52 + visual `<LeftRelease>` copy.
* **Zsh & Large-Repo Prompt**: Custom `mrdebator.zsh-theme` combining O(1) `jj log --ignore-working-copy` with a 2-stage instant-branch + cached async `gitstatus` pipeline (so huge monorepos never stall or hide the Git branch). Includes `zoxide`, secondary `nushell` (`nu`), `wt <name>` worktree/workspace creation, and `~/.zshrc.local` overrides.
* **3-Gear Terminal PR & Diff Stack**:
  1. **`delta`** (Catppuccin Mocha hex palette via native XDG `~/.config/git/config` so `~/.gitconfig` identity is never overwritten) + **`difftastic`** (`git dft`, `git dft-pr`) for Tree-sitter AST structural diffs.
  2. **Neovim Diffview Suite** (`diff-unstaged`, `diff-commit`, `diff-pr` / `<leader>gp`) via `diffview.nvim` with full LSP inside diffs.
  3. **`gh-dash`** (`Ctrl+a g` / `prd`) for terminal GitHub PR triage.
* **Agent-Safe Neovim Co-Editing**: `focus-events on` + `autoread` + disk-mtime autosave guard prevent stale buffers from clobbering adjacent agent edits, paired with native OSC 52 mouse-drag clipboard copy.
* **Container Sandboxing & Headless Streaming (`--personal`)**: Automated gVisor (`runsc`) setup on Linux and on-demand BetterDisplay + Sunshine + Moonlight (`remote-gui`) for macOS.

## Prerequisites

* Unix-based OS (macOS, Fedora/RHEL, Debian/Ubuntu)
* Git, Go (for compiling `cmd/spidey`), GNU Stow
* A Nerd Font for terminal glyphs (JetBrainsMono Nerd Font installed automatically)

## Installation

### Automated Setup

```bash
git clone https://github.com/mrdebator/an.sh.git ~/an.sh
cd ~/an.sh

# Desktop workstation (macOS / Fedora: Herdr, Alacritty, Antigravity, GUI stack)
./setup.sh --personal

# Work / remote SSH environment (system package manager + Tmux + static Go spidey, no consumer desktop apps)
./setup.sh --work
```

Install or rebuild a single component:

```bash
./setup.sh --target spidey
./setup.sh --target herdr
./setup.sh --target neovim
./setup.sh --target zsh
./setup.sh --target antigravity
```

## Essential Key Bindings

| Context | Key / Command | Action |
| --- | --- | --- |
| **Herdr & Tmux** | `Ctrl+a \|` / `-` | Vertical / horizontal split in current directory |
| | `Alt+←→↑↓` / `Alt+Shift+H/L` | Navigate panes / cycle tabs or windows |
| | `Ctrl+a e` / `Ctrl+a g` | Toggle 50/50 vertical Neovim split / open `gh-dash` PR popup |
| **Herdr (`--personal`)** | `Ctrl+a b` | Toggle scrollable vertical sidebar (`hidden` when collapsed) |
| **Tmux (`--work`)** | `Ctrl+a Space` | Open `spidey` semantic workstream & history `fzf` palette |
| **Neovim (PR & Git)** | `Space gp` | Open PR Review Mode (`origin/HEAD...HEAD --imply-local`) |
| | `Space gh` / `gH` | Current file history / branch commit walkthrough |
| | `Space gm` / `gc` / `gg` | Merge editor / close Diffview / `vim-flog` git graph |
| **Neovim (Core)** | `Space ff` / `fg` / `e` | Find files / Live grep (Telescope) / Neo-tree |
| | `gd` / `K` / `Space db` | Go to definition / Hover docs / Toggle DAP breakpoint |
| **Shell** | `wt <name>` | Create isolated git worktree or `jj` workspace |
| | `diff-unstaged` / `diff-commit` / `diff-pr` | Working tree / last commit / PR Diffview vs. `origin` |
| | `prd` / `dft` | `gh-dash` PR dashboard / `difftastic` AST diff |

See [cheatsheet.md](cheatsheet.md) for the full command reference.

## Maintenance

```bash
cd ~/an.sh
git pull --rebase
./setup.sh --personal   # or --work
```

## License

This project is licensed under the MIT License - see the [LICENSE](LICENSE) file for details.
