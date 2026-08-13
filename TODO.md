# Project TODOs

## Completed ✓
- ✓ Add error handling for malformed files (comprehensive error handling implemented)
- ✓ Implement recursive directory scanning (with configurable depth limits)
- ✓ Add configuration file support (TOML configuration with user/project-specific overrides)
- ✓ Add CSV export (`--csv`, one flattened row per project)
- ✓ Fix verbose debug output skipping projects with only Ideas debug info
- ✓ Add `repo_url` to CSV/JSON output (git remote normalized to a browsable link)
- ✓ Add recency to importance scoring (surfaces active projects with no tracked TODOs/issues/ideas)
- ✓ Fix table width calculation overflowing the terminal on narrow screens; add stacked fallback layout below the minimum table width
- ✓ Implement project health scoring based on maintenance indicators (see HEALTH.md)
- ✓ Show Health in the default table; show TODOs/Issues as separate `#todo`/`#issue` columns (Ideas stays out of the compact table, still in `-V`/JSON/CSV/vertical layout)

## Future Enhancements
- Add caching mechanism for git operations to improve performance on large repositories
- Implement plugin system for custom technology detectors
- Add YAML export
- Add support for detecting containerized projects (Docker Compose, Kubernetes)