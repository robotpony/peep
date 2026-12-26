# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Project Overview

This is "p" (peep) - a sophisticated command-line tool for analyzing and summarizing software projects in directories. The tool recursively scans folders to identify projects, extracts comprehensive metadata, and presents organized summaries in table or JSON format with intelligent project importance scoring.

## Architecture

### Documentation and project settings:
- A single README.md file documenting the tool's usage
- Claude Code settings in `.claude/settings.local.json` with bash permissions for `find` and `ls` commands

### Design

`p` is a comprehensive Python script (version 1.6.1) for analyzing software projects with the following capabilities:

- **Recursive Directory Scanning**: Configurable depth limits and smart exclusion of common build/cache directories
- **Project Detection**: Identifies projects via README files, package manifests, git repositories, and code patterns
- **Technology Recognition**: Auto-detects 20+ technologies including Python, JavaScript, Rust, Go, Docker, and frameworks
- **Git Integration**: Shows branch names, commit status, sync state, and a browsable remote URL for each repository
- **Enhanced TODO/Issue Tracking**: Structured parsing of markdown files plus inline code comment scanning
- **Importance Scoring**: Intelligent prioritization based on open issues, git changes, pending TODOs, and recency
- **Health Scoring**: Separate 0-100 maintainability score (tests, CI, license, docs, remote, recent activity, stagnation penalty), shown in the default table's Health column, plus JSON/CSV/`-V`; see HEALTH.md
- **Status Report**: `--report` gathers git state, open plan items, unanswered questions, and drafts as Markdown, or as a `report` object per project with `-j`. It must never write to a scanned project or use the network, and its extra git calls run only in this mode
- **Multiple Output Formats**: Rich terminal tables, JSON, or CSV for programmatic use
- **Configuration Support**: TOML-based configuration with user and project-specific overrides

## Development Commands

### Testing
```bash
python -m pytest test/test_p.py -v
```

### Running the Tool
```bash
# Direct execution
./p [directory] [options]

# With Python interpreter
python p [directory] [options]
```

### Development Testing
```bash
# Test basic functionality
./p --help
./p --version

# Test scanning current directory
./p . -V

# Test JSON output
./p . -j
```

## Key Features

- **Smart Project Detection**: Automatically identifies projects via README files, package manifests, git repos, and code patterns
- **Technology Auto-Detection**: Recognizes 20+ technologies and frameworks from project files and dependencies
- **Advanced Git Integration**: Shows branch names, status indicators (✓ M A D ? U ↑ ↓ ↕), sync state, and the origin remote normalized to a browsable URL
- **Enhanced TODO/Issue Tracking**: Structured markdown parsing plus inline comment scanning with priority scoring
- **Importance-Based Sorting**: Intelligent ranking by issues, git changes, TODOs, and project activity
- **Flexible Display Options**: Compact view by default (`#todo` and `#issue` as separate columns plus a Health column; Ideas isn't shown in the compact table), optional name column, Unicode table formatting with responsive column sizing (long-text columns absorb the shrink first; a stacked layout replaces the table if the terminal is too narrow for one)
- **JSON Export**: Machine-readable output for integration with other tools
- **TOML Configuration**: User and project-specific configuration files for customization
- **Verbose Debug Mode**: Detailed source information for technology detection and metrics
- **Extensible Architecture**: Plugin-like technology detection with custom file pattern support

## Usage Pattern

The tool is invoked as:
```
p [folder] [options]
```

### Core Options
- `-s, --sort [alpha|modified|created|importance]`: Sort projects (default: importance)
- `-j, --json`: Output results as JSON (mutually exclusive with `--csv`)
- `--csv`: Output results as CSV, one row per project (mutually exclusive with `-j`)
- `--report`: Print a Markdown status report (combines with `-j`, not with `--csv` or `--preview`)
- `-V, --verbose`: Show debug information about sources of TODOs, issues, and technologies
- `--show-name`: Include Name column in table output (off by default for compact display)
- `--no-progress`: Disable progress indicators
- `--exclude EXCLUDE`: Additional directories to exclude (repeatable)
- `--filter FILTER`: Additional directories to filter/ignore (repeatable, default: archive)
- `-h, --help`: Display help message
- `-v, --version`: Display version (currently 1.6.1)

### Configuration
Supports TOML configuration files:
- `~/.config/p/config.toml` (global)
- `p.toml` or `.p.toml` (project-specific)

### Output Formats
- **Table**: Rich Unicode terminal tables with responsive sizing
- **JSON**: Structured data with full metadata for programmatic use
- **Report**: Markdown status report (`--report`); see README's Status Report section for what counts as open, waiting, or a draft
- **CSV**: One flattened row per project (`--csv`) for spreadsheets and quick scripting
- **Verbose**: Additional debug information showing technology detection sources
