# (p)eep 

Display a summary of projects in specified folders (or from the CWD). It answers 
the question, "where are these projects at," more or less.

### Sample Output

**Default output (compact, name column hidden):**
```
➜ ./p ..

┌──────────────────┬────────┬─────┬──────────────────────────────┬────────┬────────┬────────┐
│ Project          │ Branch │ Git │ Stack                        │ #todo  │ #issue │ Health │
├──────────────────┼────────┼─────┼──────────────────────────────┼────────┼────────┼────────┤
│ thwarter         │ main   │ ✓   │ Rust                         │ 15/170 │ 86/86  │ 65     │
│ oview            │ main   │ ?   │ Python, Hugo                 │ 0/0    │ 42/42  │ 55     │
│ peep             │ main   │ M   │ Python                       │ 11/19  │ 14/14  │ 80     │
│ spacecommand.ca  │ main   │ M?  │ JS, node.js, npm, react      │ 6/70   │ 3/3    │ 40     │
│ statsim          │ main   │ M   │ JS, node.js, npm, typescript │ 0/131  │ 0/0    │ 50     │
│ robotpony-render │ main   │ ↑?  │ JS, node.js, npm, typescript │ 2/2    │ 0/0    │ 70     │
│ w42              │ main   │ M   │ Hugo                         │ 0/0    │ 0/0    │ 35     │
└──────────────────┴────────┴─────┴──────────────────────────────┴────────┴────────┴────────┘
```

`#todo` and `#issue` are `inline/total` and `open/total` respectively. Ideas isn't shown in the compact table, it's still tracked and scored, just available via `-V`, `-j`/`--json`, `--csv`, and the narrow-terminal stacked layout instead. See [Display Format](#display-format) below.


## Features

- **Smart Project Detection**: Automatically identifies projects by README.md, package.json, git repos, and other indicators
- **Technology Stack Detection**: Recognizes 20+ technologies including Python, JavaScript, Rust, Go, Docker, and more
- **Git Integration**: Shows branch names and status indicators (clean ✓, modified M, untracked ?, ahead ↑, behind ↓)
- **Enhanced TODO/Issue/Ideas Tracking**: Structured parsing of markdown files plus inline code comment scanning with priority scoring
- **Importance Scoring**: Smart sorting that prioritizes projects with issues, git changes, or TODOs
- **Health Scoring**: Structural maintainability score (tests, CI, license, docs, backup, recent activity), separate from importance; available in JSON, CSV, and `-V` output (see [HEALTH.md](HEALTH.md))
- **Flexible Display**: Compact view by default, optional name column for additional project information, table adapts to terminal width and drops to a stacked layout when even a minimum-width table won't fit
- **Configurable**: Extensive configuration support via TOML files
- **Multiple Output Formats**: Table (default), JSON, or CSV for programmatic use
- **Deep Scanning**: Recursively scans subdirectories with configurable depth limits
- **Filtering**: Skip unwanted directories like node_modules, .git, __pycache__

## Usage

```bash
# Basic usage
./p

# Show project names in addition to folder names
./p --show-name

# Scan a specific directory
./p /path/to/projects

# Sort by different criteria
./p -s alpha          # alphabetical
./p -s modified       # last modified (newest first)
./p -s created        # creation time (newest first) 
./p -s importance     # issues, git status, TODOs (default)

# Combine options
./p --show-name -s alpha /path/to/projects

# JSON output for scripts (always includes all data)
./p -j /path/to/projects

# CSV output for spreadsheets (one row per project)
./p --csv /path/to/projects > projects.csv

# Verbose mode with debug information
./p -V /path/to/projects

# Exclude additional directories
./p --exclude temp --exclude backup

# Disable progress indicators
./p --no-progress
```


### Configuration

Customize behavior with TOML configuration files:

- `~/.config/p/config.toml` (global)
- `p.toml` or `.p.toml` (project-specific)

### Example Configuration

```toml
# Display settings
max_project_name_length = 30
max_folder_name_length = 25
show_progress = true
show_name_column = false      # Set to true to show Name column by default

# Git settings  
default_git_branch = "main"
git_timeout = 10

# Importance scoring: recency settings
recency_score_max = 100        # Score for a project modified today
recency_score_days = 90        # Days until recency score decays to 0

# Health scoring settings
health_recency_days = 180      # Days until the commit-recency signal decays to 0
health_stagnant_days = 365     # Days without a commit before open work counts as stagnant

[health_weights]                # Optional: override any subset of the default point values
tests = 30

# Scanning settings
max_scan_depth = 15
exclude_dirs = ["target", "build", "dist"]
exclude_patterns = ["temp", "backup"]
filter_dirs = ["archive", "old"]

# Ideas tracking configuration
ideas_subfolders = ["ideas", "docs", "design"]
ideas_file_patterns = ["IDEAS", "IDEA"]
ideas_extensions = [".md", ".txt", ""]

# Custom technology detection
[custom_tech_files]
"deno.json" = ["Deno"]
"poetry.lock" = ["Python", "Poetry"]

[custom_package_deps]
"svelte" = "Svelte"
"@nestjs/core" = "NestJS"
```

### CSV Output

`--csv` writes one row per project with these columns: `folder`, `name`, `branch`, `git_status`, `repo_url`, `technologies` (semicolon-separated), `todo_inline`, `todo_total`, `issue_open`, `issue_total`, `ideas_open`, `ideas_total`, `importance_score`, `health_score`, `path`. `repo_url` is the git `origin` remote normalized to a browsable HTTPS link (works for `git@host:owner/repo.git` and `ssh://` remotes, not just plain `https://`) and is blank for repos with no remote configured. Use `-j`/`--json` instead if you need the full nested metrics (per-file sources, priority counts, labels, or the per-signal health breakdown).

### Terminal Width Adaptation

The table sizes its columns to the terminal on every run (`shutil.get_terminal_size()`, or the `COLUMNS` environment variable if set). When there's not enough room for every column at its natural width, `Project`/`Name`, `Branch`, and `Stack` shrink first, down to `min_column_width` (default 8) each; `Git`, `#todo`, `#issue`, and `Health` stay at their natural width since they're short counts where truncation would hide real data rather than just wrap a name.

If the terminal is too narrow to fit even those minimum-width columns, `p` switches to a stacked layout, one block per project, instead of rendering a table wider than the screen:

```
peep  [main] M?
  Stack:  Python
  TODOs: 11/21   Issues: 41/44   Ideas: 1/3
  Health: 80/100
  Repo:   https://github.com/robotpony/peep
```

## Git Status Indicators

- `✓` Clean repository (no changes, up to date)
- `M` Modified files
- `A` Added files  
- `D` Deleted files
- `?` Untracked files
- `U` Merge conflicts
- `↑` Branch ahead of remote
- `↓` Branch behind remote
- `↕` Branch diverged from remote

## Technology Detection

Automatically detects technologies from:
- **Project Files**: package.json, requirements.txt, Cargo.toml, go.mod, etc.
- **Source Code**: .py, .js, .rs, .go files in project directories
- **Executables**: Python scripts with shebangs (#!/usr/bin/env python3)
- **Dependencies**: React, Vue, Angular, TypeScript from package.json
- **Custom**: Add your own via configuration

Supports: JavaScript, Python, Rust, Go, Java, PHP, Ruby, Docker, and many more.

**Special Cases:**
- Python detection includes traditional files (requirements.txt, setup.py), source files, executables with shebangs, and test files
- Early-stage projects (README-only, empty git repos, planning documents) are marked as `n/a`

## TODO, Issue, and Ideas Tracking

The tool provides enhanced tracking of project tasks, issues, and ideas:

### Display Format

The default table shows `#todo` and `#issue` as separate columns. Ideas isn't given a default-table column, it's still scanned and scored, just shown via `-V`, `-j`/`--json`, `--csv`, and the narrow-terminal stacked layout.

- **TODOs**: Shows `inline/structured` format (e.g., `5/12` = 5 inline TODOs in code, 12 total items)
- **Issues**: Shows `open/total` format (e.g., `3/8` = 3 open issues, 8 total items)
- **Ideas**: Shows `open/total` format (e.g., `3/5` = 3 open ideas, 5 total items)

### Sources Detected
- **Structured Files**: TODO.md, TODOS.md, ISSUES.md, BUGS.md, IDEAS.md in root and subfolders
- **Inline Comments**: TODO, FIXME, BUG, HACK comments in source code
- **Priority Detection**: High/medium/low priority markers in markdown content
- **Completion Tracking**: Markdown checkboxes `[x]` for completed items

#### File Detection Patterns
- **TODOs**: TODO.md files in root, tasks/, docs/, design/ folders
- **Issues**: ISSUES.md, BUGS.md files in root, bugs/, issues/, tasks/, docs/, design/ folders  
- **Ideas**: IDEAS.md files in root, ideas/, docs/, design/ folders

### Importance Scoring
Projects are automatically scored based on:
- Issue severity and priority markers
- Open vs. completed item ratios for TODOs, issues, and ideas
- Git repository status (uncommitted changes)
- TODO urgency (FIXME/BUG comments weighted higher)
- Active idea development (projects with many ideas score higher)
- Recency of modification (decays over `recency_score_days`, default 90 days), so an actively-worked-on project still surfaces even if it has no TODO.md, ISSUES.md, or IDEAS.md to track

### Health Scoring

Importance measures urgency, health measures whether a project is built to last. They're deliberately separate: a project can be high-importance and healthy (active, well-maintained, with a backlog) or low-importance and unhealthy (quiet because it's abandoned, not because it's done). Full spec in [HEALTH.md](HEALTH.md).

`health_score` (0-100) shows in the default table's **Health** column, and is available via `-j`/`--json` and `--csv`. `-V` shows the per-signal breakdown behind the number. Scored from:

- Has tests (25 pts): a `test/`/`tests/` directory, a pytest config marker, or `test_*`/`*_test` files
- Has CI config (20 pts): GitHub Actions, GitLab CI, CircleCI, or a Jenkinsfile
- Has a license (10 pts): `LICENSE`, `LICENSE.md`, or `COPYING` in the project root
- Has a real README (10 pts): more than a title line
- Has a remote configured (10 pts): work backed up somewhere other than one machine
- Recent commit activity (up to 25 pts, decays over `health_recency_days`, default 180 days)

A **stagnation penalty** (-20 pts by default) applies when a project has open TODOs or issues *and* no commit in `health_stagnant_days` (default 365 days), known work that's been abandoned, not just quiet.

Weights are overridable via a `[health_weights]` table in TOML config; see the Example Configuration below.

## Options

- `-s, --sort [alpha|modified|created|importance]`: Sort projects
- `-j, --json`: Output results as JSON (mutually exclusive with `--csv`)
- `--csv`: Output results as CSV, one row per project (mutually exclusive with `-j`)
- `-V, --verbose`: Show debug information about sources of TODOs, issues, ideas, and technologies
- `--show-name`: Include Name column in table output (off by default for compact display)
- `--no-progress`: Disable progress indicators  
- `--exclude EXCLUDE`: Additional directories to exclude (repeatable)
- `--filter FILTER`: Additional directories to filter/ignore (repeatable, default: archive)
- `-h, --help`: Display help message
- `-v, --version`: Display version

## Requirements

- Python 3.7+
- Git (for repository information)
- Optional: tomli/tomllib for TOML configuration (Python 3.11+ has built-in support)
