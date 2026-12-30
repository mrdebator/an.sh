# Global Agent Rules

## Version Control (`jj` First)
- **Instantiate & use colocated `jj` on every repository**: Whenever `jj` is installed (`command -v jj`), always use colocated Jujutsu (`jj`) instead of raw `git` across every repository you work on—including repositories that have historically only used plain Git (run `jj git init --colocate` automatically when `.jj/` is absent, and initialize brand-new repositories with `jj git init --colocate`). Read and follow the `jj-stack-review` skill before initializing VCS, creating or rewriting commits, addressing PR/code-review feedback, or pushing branches.
