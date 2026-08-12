# Project TODOs

## Completed ✓
- ✓ Add error handling for malformed files (comprehensive error handling implemented)
- ✓ Implement recursive directory scanning (with configurable depth limits)
- ✓ Add configuration file support (TOML configuration with user/project-specific overrides)
- ✓ Add CSV export (`--csv`, one flattened row per project)
- ✓ Fix verbose debug output skipping projects with only Ideas debug info

## Future Enhancements
- Add caching mechanism for git operations to improve performance on large repositories
- Implement plugin system for custom technology detectors
- Add YAML export
- Add support for detecting containerized projects (Docker Compose, Kubernetes)
- Implement project health scoring based on maintenance indicators