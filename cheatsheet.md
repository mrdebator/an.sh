# Development Environment Cheatsheet (`an.sh` v2 "Spidey Edition")

## Multiplexer Commands (Herdr `--personal` & Tmux `--work`)

**Prefix Key:** `Ctrl+a` (shared 1:1 across both Herdr and Tmux)

### Sessions, Workstreams & Agent Orchestration

| **Key / Command** | **Action** | **Environment** |
| ----------------- | ---------- | --------------- |
| `Ctrl+a b` | Toggle scrollable vertical `Workspaces -> Tabs` sidebar (`hidden` when collapsed) | Herdr (`--personal`) |
| `Ctrl+a Space` | Open `spidey` `fzf` Workstream & Agent History palette (`Enter` jump/resume, `Ctrl-r` rename & lock, `Ctrl-n` new workstream, `Ctrl-b` bind conversation) | Tmux (`--work`) |
| `ws` / `sw` | Launch `spidey` switcher (auto-restores saved sessions lazily if outside Tmux) | Shell |
| `wt <name>` | Create & `cd` into isolated `git worktree` (or `jj workspace`) for parallel agent work | Shell |
| `Ctrl+a e` | Toggle/focus 50/50 vertical Neovim split alongside active agent pane | Herdr & Tmux |
| `Ctrl+a g` | Open `gh-dash` GitHub PR dashboard in centered popup | Herdr & Tmux |
| `Ctrl+a d` / `$` | Detach session / rename session | Tmux |

### Window / Tab & Pane Management

| **Key** | **Action** |
| ------- | ---------- |
| `Ctrl+a c` | Create new window / tab |
| `Ctrl+a ,` | Rename window (Tmux) |
| `Ctrl+a \|` / `-` | Split vertical (right) / horizontal (down) in current directory |
| `Ctrl+a x` / `z` | Close pane / toggle pane zoom |
| `Alt+←` `Alt+→` `Alt+↑` `Alt+↓` | Navigate panes (no prefix) |
| `Alt+Shift+H` / `Alt+Shift+L` | Previous / next window or tab (no prefix) |
| Mouse drag release / `y` | Copy-on-select via OSC 52 + clipboard toast (locally and over remote SSH) |
| `Ctrl+a [` / `]` | Enter vi copy mode / paste buffer (Tmux) |

---

## 3-Gear Terminal PR & Diff Review

| **Gear** | **Key / Command** | **Action** |
| -------- | ----------------- | ---------- |
| **Gear 1a (Line Diffs)** | `git diff` / `jj diff` | Catppuccin Mocha side-by-side diffs via `delta` (`n`/`N` jump files) |
| **Gear 1b (AST Diffs)** | `dft` / `git dft` / `git dft-pr` | Tree-sitter structural diffs via `difftastic` (ignores refactor/indent noise) |
| **Gear 2 (Multi-File PR)** | `pr-diff` or Neovim `<Space>gp` | `:DiffviewOpen origin/HEAD...HEAD --imply-local` (file tree + live LSP inside diffs) |
| **Gear 3 (GitHub PR TUI)** | `prd` or `Ctrl+a g` | Browse open PRs, CI status, and approvals in `gh-dash` |

---

## NeoVim Commands

**Leader Key:** `<Space>` (spacebar)

### 1. Agent Co-Editing & OSC 52 Clipboard

| **Key** | **Mode** | **Action** |
| ------- | -------- | ---------- |
| Mouse drag release | Visual | Auto-yank selection to system clipboard via OSC 52 while preserving visual selection |

*(Note: `autoread` + `checktime` automatically reload files modified by agents, and autosave checks disk mtime so stale buffers never overwrite external agent edits.)*

### 2. Essential Modal Editing

| **Key(s)** | **Action** |
| ---------- | ---------- |
| `i` / `a` / `o` / `O` | Insert before / append after / open line below / above |
| `v` / `V` / `Ctrl+v` | Character / line / block Visual mode |
| `Ctrl+d` / `Ctrl+u` | Half page down / up (cursor centered) |
| `n` / `N` | Next / previous search match (centered) |
| `J` / `K` (Visual) | Move selected lines down / up |
| `<Space>p` (Visual) | Paste without overwriting yank register |
| `diw` / `ci"` / `yi(` / `di{` | Common text object edits |

### 3. File & Project Navigation

| **Key** | **Action** |
| ------- | ---------- |
| `<Space>ff` / `fg` | Telescope Find Files / Live Grep |
| `<Space>fb` / `fr` / `fs` / `fw` | Buffers / Recent files / Symbols / Word under cursor |
| `<Space>e` | Toggle Neo-tree file explorer |
| `<Space>sr` | Search & Replace (Spectre) |

### 4. Windows, Buffers & Code Intelligence (LSP)

| **Key** | **Action** |
| ------- | ---------- |
| `Ctrl+h/j/k/l` | Navigate Neovim splits |
| `Shift+h` / `Shift+l` | Previous / next buffer |
| `<Space>sv` / `sh` / `se` / `sx` | Vertical split / horizontal split / equalize / close |
| `<Space>bd` / `wq` / `qq` | Delete buffer / save & quit all / force quit all |
| `gd` / `gD` / `gi` / `gr` / `K` | Definition / Declaration / Implementation / References / Hover docs |
| `<Space>rn` / `ca` / `F` | Rename symbol / Code actions / Format file |
| `[d` / `]d` / `<Space>d` | Previous / next diagnostic / Show diagnostic float |

### 5. Git & Diffview

| **Key** | **Action** |
| ------- | ---------- |
| `<Space>gp` | PR Review Mode (`:DiffviewOpen origin/HEAD...HEAD --imply-local`) |
| `<Space>gh` / `gH` | Current file history / branch commit walkthrough |
| `<Space>gm` / `gc` | Open 3-way merge & working-tree diff / close Diffview |
| `<Space>gg` | Git commit graph (`vim-flog`) |

### 6. Debugging (DAP — Go `delve` & C/C++/Rust `codelldb`)

| **Key** | **Action** |
| ------- | ---------- |
| `<Space>db` / `dc` / `dl` | Toggle breakpoint / Continue / Launch last |
| `<Space>dj` / `dk` / `do` | Step over / Step into / Step out |
| `<Space>dr` / `dq` | Open REPL / Terminate session |

---

## Essential CLI & Shell Utilities

```bash
spidey restore             # Recreate saved Tmux topology & attach (use -d to stay detached)
spidey snapshot            # Snapshot current Tmux sessions/windows to web.json
nu                         # Launch Nushell secondary REPL for JSON/log tables
herdr --default-config     # Inspect all available Herdr config.toml options
git dft-pr                 # Structural AST diff (difftastic) of current PR
```
