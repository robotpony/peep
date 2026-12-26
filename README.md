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
- **HTML Preview**: `--preview` generates a sortable, filterable HTML page with tooltips and opens it in a browser (see [HTML Preview](#html-preview))
- **Status Report**: `--report` prints a Markdown report of git state, open plan items, unanswered questions, and drafts (see [Status Report](#status-report))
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

# Generate an HTML preview and open it in a browser
./p --preview /path/to/projects

# Print a status report as Markdown, or as JSON
./p --report /path/to/projects > report.md
./p --report -j /path/to/projects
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

[importance_weights]           # Optional: override any subset of the default point values
issue_open = 30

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

# Status report (--report)
report_max_items = 5          # Items listed before "and N more"
report_max_files = 6          # Plan files detailed per project
report_max_text = 160         # Characters of an item's text
report_skip_dirs = ["old-docs"]  # Folders not to read Markdown from
report_owner = "Ana"          # Default: first name in git's user.name

# Custom technology detection
[custom_tech_files]
"deno.json" = ["Deno"]
"poetry.lock" = ["Python", "Poetry"]

[custom_package_deps]
"svelte" = "Svelte"
"@nestjs/core" = "NestJS"
```

### CSV Output

`--csv` writes one row per project with these columns: `folder`, `name`, `branch`, `git_status`, `repo_url`, `duplicate_of`, `technologies` (semicolon-separated), `todo_inline`, `todo_total`, `issue_open`, `issue_total`, `ideas_open`, `ideas_total`, `importance_score`, `health_score`, `path`. `repo_url` is the git `origin` remote normalized to a browsable HTTPS link (works for `git@host:owner/repo.git` and `ssh://` remotes, not just plain `https://`) and is blank for repos with no remote configured. Any username, password, token or query in the remote is dropped, in every output. `duplicate_of` lists the paths (semicolon-separated) of other scanned projects sharing this project's remote, blank when it isn't a duplicate; see [Duplicate Detection](#duplicate-detection). Use `-j`/`--json` instead if you need the full nested metrics (per-file sources, priority counts, labels, or the per-signal health breakdown).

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
- `≡` Prefix: duplicate clone of another scanned project (see [Duplicate Detection](#duplicate-detection)), e.g. `≡M`

## Duplicate Detection

`p` flags projects that share a git remote with another project in the same scan, the kind of thing that happens when a repo gets cloned twice under different folder names. Detection is free: it reuses the remote URL already fetched for the Git column, then groups projects by that normalized URL after the scan (no extra `git` calls).

A duplicate's Git column shows `≡` prefixed to its usual status, e.g. `≡M` for a duplicate with uncommitted changes, `≡✓` for a clean one. The prefix is placed first so it survives the column's 4-character truncation on narrow terminals. In the stacked layout (`-j`/`--json`, `--csv`, or a too-narrow terminal), the other paths are shown in full: `Dup of: /path/to/other-clone` or the `duplicate_of` CSV column.

Matching is by exact remote URL (owner/repo), not just repo name, so two unrelated repos that happen to share a name aren't flagged. Linked git worktrees (`git worktree add`) are excluded, since several worktrees off one remote is intentional, not an accidental clone.

## HTML Preview

`./p --preview` writes a self-contained HTML page to `<scanned-folder>/index.html` and opens it in your default browser. It's the same project data as the table, but with room the terminal doesn't have:

- **Importance column**: a leading `#` column shows `importance_score`, sortable like any other column; it's unlabelled beyond the hashtag since the header tooltip explains it.
- **Sortable columns**: click a column header to re-sort; click again to reverse.
- **Filter box**: narrows the list by name, folder, or tech stack as you type.
- **Header tooltips**: hover (or focus, via keyboard) the `⌘` icon next to a column title for a one-line explanation of what it shows; the title itself isn't a hover target, so the sort button stays the only thing that reacts to it.
- **Tooltips**: hover (or focus, via keyboard) a Project/Git/#todo/#issue/Health cell for detail the compact table can't show: the full local path and repo name, full status meanings, TODO/issue priority and label breakdowns, the per-signal health score (same data as `-V`), and links to the repo, README, and project folder.
- **Duplicate cross-links**: a `dup` tag next to a flagged project's name jumps to and briefly highlights the other clone's row.
- **Attention tags**: `dup`, `stagnant`, and `low health` (below `PREVIEW_LOW_HEALTH_THRESHOLD`, 40 by default) render as small avocado tags. Hovering (or focusing) one explains the specific reason it fired, the other duplicate's remote, the stagnation penalty and threshold, or the health score against the flag cutoff. There's no red/yellow severity colour, the visual style (see below) only has two accents.

The page is one file with no external requests: CSS and JS are inline, the project data is embedded as JSON, and there's no server or build step. The filename is fixed at `index.html` on purpose, so `python -m http.server` in that directory serves it directly. Because of that, `p` refuses to overwrite an `index.html` it didn't generate itself (it checks for a marker comment first), so it won't clobber a real one already in the scanned folder.

Visual style is adapted from [warped-next](https://github.com/robotpony/warped-next)'s Techie direction (`visual-style-next/techie/`): dark chocolate-brown ground, Fira Code, and exactly two accent colours (avocado for interactive/live state, mustard for titles only). The CSS is original to `p`, not read from that project at runtime, so the preview renders correctly even without it checked out; if Fira Code isn't installed locally, it falls back to the system monospace font.

## Status Report

`./p --report [folder]` answers "where do things stand?" in Markdown, for a person or a Claude session to read. It gathers facts and cites them as `file:line`; deciding what matters is up to the reader. A table comes first, then a section per project. Projects that are clean, pushed, and have nothing found open get one line each at the end.

For each project it reports:

- **Git**: the last commit; staged, modified, untracked, and conflicted files; an unfinished merge, rebase, or cherry-pick; ahead and behind, with the date of the last fetch; stashes; branches with commits on no remote; linked worktrees; and whether there's a remote at all. `.DS_Store` is ignored.
- **Plan**: unchecked `- [ ]` boxes in files named for a plan, to-do list, bugs, issues, testing, review, roadmap, ideas, or backlog, anywhere in the project. The first section with open items is listed, and later ones are counted. Plain bullets count under an `## Open` heading. An item with `#snooze/YYYY-MM-DD` shows as due once the date comes, and is only counted until then. Files with no checkboxes are named as not counted.
- **Waiting on the owner**: blank `Answer:` lines, which are reliable, and items under headings such as Open questions, Questions, Open, or Waiting, which are a guess. Items that are struck through, have an answer, or say Answered, Decided, or Settled are left out.
- **Writing**: Markdown with `draft: true` front matter, or in a drafts, outline, or story folder, with its word count and date.

The report never writes to a project and never uses the network, so ahead and behind are only as fresh as the last fetch. It strips credentials from URLs, hides common token formats, and doesn't read files named for secrets.

Worktrees and submodules are covered by their parent repo. A second clean clone at the same commit points to the first. Hidden folders, build output, templates, test fixtures, and archived or completed work are skipped.

With `-j`, each project in the usual JSON gets a `report` object with the same data, holding up to 20 items per section where the Markdown shows 5. `--report` doesn't combine with `--csv` or `--preview`.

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
- **Monorepos**: if the project root has no marker files of its own, `p` also checks one level into each immediate subdirectory (skipping `exclude_dirs`/hidden dirs) for the same markers, so a repo of several sibling packages sharing one README and git history, but no root `package.json`, still gets a Stack instead of coming back blank. `-V` shows which subdirectory each signal came from.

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

`importance_score` is unbounded and drives the default sort (`-s importance`). It answers "what needs attention right now," scored from:

- Open issue items (50 pts each), plus a bonus for high (75 pts) or medium (20 pts) priority markers, plus 1x the issue's raw severity score
- Git repository status (100 pts if there are uncommitted changes)
- TODO items (5 pts each), with inline FIXME (25 pts) and BUG (40 pts) comments weighted higher, plus 1x the TODO's raw severity score
- Recency of the last commit (up to 100 pts, decays over `recency_score_days`, default 90 days), so an actively-worked-on project still surfaces even if it has no TODO.md or ISSUES.md to track

Weights are chosen so a single open issue, an uncommitted change, and a same-day commit land in the same rough order of magnitude: a genuinely urgent signal (a high-priority open issue) can still outrank routine activity, but tracking overhead alone won't bury a project you touched an hour ago. Weights are overridable via an `[importance_weights]` table in TOML config, same pattern as `[health_weights]` below.

Ideas (`IDEAS.md`) aren't scored into importance; they exist purely as a backlog you can see via `-V`, `-j`, or `--csv`.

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
- `-j, --json`: Output results as JSON (mutually exclusive with `--csv`/`--preview`)
- `--csv`: Output results as CSV, one row per project (mutually exclusive with `-j`/`--preview`)
- `--preview`: Generate an HTML preview page (`<folder>/index.html`) and open it in a browser (mutually exclusive with `-j`/`--csv`); see [HTML Preview](#html-preview)
- `--report`: Print a Markdown status report, or add its data to the JSON with `-j` (not with `--csv`/`--preview`); see [Status Report](#status-report)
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
