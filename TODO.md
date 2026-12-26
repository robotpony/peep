# Project TODOs

## Completed [x]
- [x] Add error handling for malformed files (comprehensive error handling implemented)
- [x] Implement recursive directory scanning (with configurable depth limits)
- [x] Add configuration file support (TOML configuration with user/project-specific overrides)
- [x] Add CSV export (`--csv`, one flattened row per project)
- [x] Fix verbose debug output skipping projects with only Ideas debug info
- [x] Add `repo_url` to CSV/JSON output (git remote normalized to a browsable link)
- [x] Add recency to importance scoring (surfaces active projects with no tracked TODOs/issues/ideas)
- [x] Fix table width calculation overflowing the terminal on narrow screens; add stacked fallback layout below the minimum table width
- [x] Implement project health scoring based on maintenance indicators (see HEALTH.md)
- [x] Show Health in the default table; show TODOs/Issues as separate `#todo`/`#issue` columns (Ideas stays out of the compact table, still in `-V`/JSON/CSV/vertical layout)
- [x] Fix importance recency scoring using the project directory's mtime, which doesn't update when an existing tracked file is edited (only on add/remove/rename); now prefers last commit time
- [x] Fix health's stagnation penalty counting checked-off TODO.md items as "open work"; now uses open-only counts
- [x] Fix narrow-terminal vertical layout showing '[x]' (clean repo) for non-git project directories
- [x] Extract the duplicated linear-decay formula (importance recency, health recency) into a shared `calculate_linear_decay_score()` helper
- [x] Unify branch+status into a single git call (`get_git_branch_and_status`), cutting git subprocess spawns per project from 4 to 3
- [x] Add a status report (`--report`: git state, open plan items, unanswered questions, and drafts, as Markdown or JSON)
- [x] Drop credentials from remote URLs in every output (they were only stripped in the report)

## Future Enhancements
- [x] Add caching mechanism for git operations to improve performance on large repositories (proposal: see [GIT_CACHE.md](GIT_CACHE.md))
- Implement plugin system for custom technology detectors
- Add YAML export
- Add support for detecting containerized projects (Docker Compose, Kubernetes)
