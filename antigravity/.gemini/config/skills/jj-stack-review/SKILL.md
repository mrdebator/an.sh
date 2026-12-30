---
name: jj-stack-review
description: >-
  Default Jujutsu (jj) version-control workflow for every repository (including repositories
  that have historically only used plain Git): automatically instantiate colocated jj via
  jj git init --colocate, author clean atomic commit stacks, route PR and auto-reviewer fixes
  directly into the relevant commits (via jj absorb and path-scoped jj squash) instead of
  appending fixup commits, and audit/publish stacks with secondary workspaces and Neovim
  Diffview. Activate whenever initializing VCS, creating commits, addressing PR/reviewer
  comments, refactoring branch history, or reviewing/pushing changes.
---

# Colocated `jj` Workflow: Atomic Stacks & In-Place PR Review Fixes

Whenever `jj` is installed (`command -v jj`), always instantiate and use colocated `jj` rather than raw `git commit` / `git rebase -i`—even on repositories that have historically only used plain Git—so history stays atomic, linear, and free of `"fix review"` noise commits.

## Commit Strategy Decision Matrix

Follow **"Clay above `trunk()`, concrete below `trunk()`"**—every commit entering `trunk()` must be single-concern and independently buildable/passing so `git bisect` is never poisoned by broken intermediate commits or multi-subsystem monoliths:

| Scenario | Target State | Action | Why (`git pull` & `git bisect`) |
| :--- | :--- | :--- | :--- |
| **1. Fix/refinement to code introduced in current unpushed stack / open PR** | Mutable (`○` in `trunk()..@`) | `jj absorb` or `jj squash -u --into <id>` | Eliminates broken intermediate commits that poison `git bisect`. |
| **2. Orthogonal feature or bugfix while unpushed commits exist** | Mutable (`○`, different concern) | New atomic commit (`jj commit` / `jj new`) | Keeps commit scopes isolated so `git bisect` pinpoints one subsystem. |
| **3. Single mutable commit spans $>1$ independent subsystem** | Mutable (`○`, oversized) | `jj split -m "<msg>" <paths...>` | Prevents monolith commits from hiding root causes during `git bisect`. |
| **4. Normal bug in code already published on `trunk()` (`origin/main`)** | Immutable (`◆` in `::trunk()`) | Forward `fix(<scope>):` commit above `trunk()` | Preserves downstream `git pull` across devices/clones and honest timeline. |
| **5. Secret / OPSEC leak on a solo unprotected `trunk()`** | Immutable (`◆`), urgent scrub | **Confirm with user**, then `--ignore-immutable` rewrite | Only case worth force-pushing published `main` and re-syncing clones. |

## 1. Bootstrap & Atomic Authoring on Every Repository

1. **Existing Git-only repositories (`.git` present, `.jj/` absent)**:
   - Immediately instantiate colocated `jj` at the repository root:
     `jj git init --colocate`
   - *Zero pollution for Git-only teammates/CI*: `jj` automatically writes `/*` into `.jj/.gitignore`, so `git status` shows zero untracked files and tracked `.gitignore` is untouched.
   - *(If `$PWD` is a linked `git worktree` where `.git` is a pointer file rather than a directory, run `jj git init --colocate` in the main repository root first, or create a `jj workspace`.)*
2. **Brand-new repositories (no `.git/` or `.jj/`)**:
   - Initialize both `.git/` and `.jj/` together in one command:
     `jj git init --colocate`
3. **Track remote bookmarks & work off `trunk()`**:
   - Track an existing remote branch once before pushing: `jj bookmark track <branch>@origin`.
   - On shared repos, create a feature bookmark above `trunk()` (`jj new trunk()` and `jj bookmark create <feature> -r @-`) so `trunk()..@` stays naturally mutable (`○`).
4. **Keep commits single-concern (proactive `jj split` threshold)**:
   - Seal each logical unit with `jj commit -m "<type>(<scope>): <subject>"`.
   - When an overhaul spans multiple independent subsystems (e.g., routing/architecture + visual theme + build/CI pipelines) or exceeds ~600–800 changed lines across unrelated modules, split it into a 2–4 commit atomic stack rather than one monolith commit—either sequentially as you build or retroactively via non-interactive `jj split -m "<type>(<scope>): <subject>" <paths...>`.
5. **Sandbox note**: `jj` stores per-repo metadata in `~/.config/jj/repos/`; inside the Antigravity terminal sandbox, run `jj` commands with `BypassSandbox: true` if Standard Sandbox Mode hits `os error 30` on `~/.config/jj`.

## 2. Addressing PR & Auto-Reviewer Comments In-Place (Zero Fixup Commits)

When an open branch/PR has $N$ commits (e.g., `trunk()..my-branch`) and human or automated reviewers leave feedback, fold fixes **directly into the commits that own that code** rather than appending new commits that patch or reverse earlier commits in the stack:

1. **Edit & test at the stack tip (`@`)**: Stay on an empty `@` above the tip of the PR branch (`jj new <branch>`) so **all $N$ commits remain active** while editing, compiling, and running tests.
2. **Auto-route modified lines (`jj absorb`)**:
   - Apply all review fixes in `@`, verify tests pass, then run:
     `jj absorb` *(or `jj absorb <paths...>`)*
   - `jj absorb` inspects line ancestry across the mutable stack (`trunk()..@`), automatically moves each modified hunk into the specific commit that last touched those lines, and rebases descendant commits.
   - Verify exact hunk routing with `jj op show -p`.
3. **Route remaining new lines/files (`jj squash -u`)**:
   - Hunks adding brand-new files or functions (where destination cannot be inferred unambiguously) remain safely in `@`. Move each into its owning commit by Change ID:
     `jj squash -u --into <target-change-id> <path>...`
4. **Structural mid-stack rewrites (`jj edit` / `jj new -A`)**:
   - If feedback requires redesigning an earlier commit or inserting a new atomic commit mid-stack, use `jj edit <target-change-id>` or `jj new -A <target-change-id>`. `jj` automatically rebases descendants and records any signature mismatches as first-class conflicts to resolve sequentially via `jj next --edit`.
5. **Push the updated stack**:
   `jj git push -b <branch>` *(performs a safe lease-checked force-push automatically)*.
   - *Shared-PR etiquette*: In-place rewriting + force-push is the default for draft/solo PRs, auto-reviewers/linters/bots, stacked PRs, and Gerrit-style reviews. Only append a separate commit if branch protection blocks force-pushes or an active human GitHub reviewer asks to preserve incremental *"Changes since last review"* state until merge.

## 3. Deep Stack Sculpting in a Secondary `jj` Workspace (`Diffview`)

To review and clean up an entire commit stack one commit at a time without disturbing the primary checkout:

1. Pin a safety bookmark and create an isolated workspace (`wt review` or explicit):
   ```bash
   jj bookmark create raw-draft -r <branch>
   jj workspace add --name review ~/.local/share/spidey/worktrees/<repo>/review
   ```
2. Step from oldest to newest commit alongside Neovim Diffview:
   ```bash
   jj edit <first-feature-change-id>
   nvim +":DiffviewOpen @-..@"          # press R in Diffview after edits/squashes
   jj squash -u --from <fix-change-id> --into <feature-change-id> <path>...
   jj next --edit
   jj abandon <superseded-change-id>
   ```

### Critical `jj` Pitfalls to Avoid
- **Never rewrite immutable `::trunk()` (`--ignore-immutable`) for normal bugs**: Commits already on `main@origin` / `trunk()` (`◆`) are immutable so downstream clones and other devices never hit diverged `git pull` conflicts—always ship a forward `fix(<scope>):` commit instead. Reserve `--ignore-immutable` strictly for urgent secret/OPSEC scrubs on solo, unprotected repos after explicit user confirmation.
- **Always use Change IDs, never stale Git SHAs**: Every `jj squash` / `jj absorb` rebases descendants and changes their Git SHAs. Passing a pre-rebase Git SHA to `--from` or `--into` resurrects the old commit and creates `(divergent)` commits (`id/0`, `id/1`). Recover immediately with `jj undo` and use Change IDs.
- **Always pass `-u` (`--use-destination-message`)**: Prevents `jj squash` from opening an editor or concatenating fixup descriptions onto clean feature commit messages.
- **`jj -R <workspace>` path resolution**: Plain relative paths passed to `jj -R <workspace>` resolve against `$PWD`, not `<workspace>`. Pass absolute paths inside `<workspace>` or `root:<repo-relative-path>`.

## 4. Pre-Publish Audit, Workspace Sync & Cleanup

1. **Audit `trunk()..<branch>`**:
   - `jj log -r 'trunk()..'` shows zero `(conflict)` or `(divergent)` commits; `git log --stat` shows clean subjects with no squash boilerplate.
   - Run real syntax/test checks (`bash -n`, `zsh -n`, `go vet && go test -race ./...`, `python3 -m json.tool`, `tomllib`, and headless `nvim` `loadfile()` using explicit `.config` in `vim.fn.glob('.../nvim/.config/nvim/**/*.lua')` since `**` skips dot-dirs).
   - Run a diff-wide OPSEC grep before pushing to any public repository.
2. **Orphaned branch-head hygiene (`heads(all())`)**:
   - `jj bookmark delete <old-branch>` deletes only the bookmark pointer, leaving unmerged commits on that branch visible as an unbookmarked side head in `jj log`. After deleting obsolete standalone branches (e.g., retired `gh-pages` or scratch branches), check `jj log -r 'heads(all())'` and clean up unwanted dangling heads via `jj abandon '::<obsolete-head> ~ ::trunk()'`.
3. **Sync primary repo & clean up secondary workspace** (shared `.jj`/`.git` store—no merge commit needed):
   ```bash
   cd /path/to/primary/repo
   jj workspace update-stale
   jj abandon @                         # reset default@ onto a clean empty @ above branch
   jj bookmark delete raw-draft
   jj workspace forget review
   rm -rf ~/.local/share/spidey/worktrees/<repo>/review
   ```
   *(If `update-stale` preserved pre-existing uncommitted primary-repo edits in a side `(conflict)` commit, drop it explicitly via `jj abandon <stale-side-change-id>`.)*
