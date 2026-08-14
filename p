#!/usr/bin/env python3

import os
import sys
import argparse
import subprocess
import json
import csv
import io
import re
import shutil
from pathlib import Path
from datetime import datetime
from typing import Dict, List, Optional, Tuple, Union
try:
    import tomllib
except ImportError:
    try:
        import tomli as tomllib
    except ImportError:
        tomllib = None

VERSION = "1.5.2"

# Default point values for health scoring (see HEALTH.md). Kept separate from
# Config.health_weights so a partial [health_weights] override in a TOML file
# doesn't silently drop the rest of the defaults.
DEFAULT_HEALTH_WEIGHTS = {
    'tests': 25,
    'ci': 20,
    'license': 10,
    'readme': 10,
    'remote': 10,
    'recency': 25,
    'stagnation_penalty': 20,
}

HEALTH_SIGNAL_LABELS = {
    'tests': 'Has tests',
    'ci': 'Has CI config',
    'license': 'Has a license',
    'readme': 'Has a real README',
    'remote': 'Has a git remote configured',
    'recency': 'Recent commit activity',
}

# Table headers for the TODO/Issue columns. Literal hashtags rather than
# "TODOs"/"Issues" so the column's meaning doesn't need a docs lookup. Ideas
# isn't given a default-table column (see README's Display Format section);
# it stays available via -V, --json, --csv, and the narrow-terminal layout.
TODO_COLUMN_HEADER = "#todo"
ISSUE_COLUMN_HEADER = "#issue"

class Config:
    """Configuration management for the p tool."""
    
    def __init__(self):
        # Default configuration
        self.max_project_name_length = 25
        self.max_folder_name_length = 30
        self.min_column_width = 8
        self.default_git_branch = 'main'
        self.git_timeout = 5
        self.max_scan_depth = 10
        self.show_progress = True

        # Importance scoring: recency configuration
        # Ensures actively-modified projects surface even when they have no
        # tracked TODOs/issues/ideas. Score decays linearly to 0 over
        # recency_score_days, capped at recency_score_max for same-day activity.
        self.recency_score_max = 100
        self.recency_score_days = 90

        # Health scoring configuration (see HEALTH.md for the spec).
        # health_weights holds only user overrides; defaults live in
        # DEFAULT_HEALTH_WEIGHTS and are merged in at scoring time, same
        # pattern as custom_tech_files/custom_package_deps below.
        self.health_recency_days = 180
        self.health_stagnant_days = 365
        self.health_weights = {}

        # Issue tracking configuration
        self.issue_subfolders = ['bugs', 'issues', 'tasks', 'docs', 'design']
        self.issue_file_patterns = ['ISSUES', 'BUGS', 'BUG', 'ISSUE']
        self.issue_extensions = ['.md', '.txt', '']
        
        # Ideas tracking configuration
        self.ideas_subfolders = ['ideas', 'docs', 'design']
        self.ideas_file_patterns = ['IDEAS', 'IDEA']
        self.ideas_extensions = ['.md', '.txt', '']
        
        # TODO tracking configuration
        self.todo_subfolders = ['tasks', 'docs', 'design']
        self.todo_file_patterns = ['TODO']
        self.todo_extensions = ['.txt', '.md', '']
        
        # Technology detection configuration
        self.custom_tech_files = {}
        self.custom_package_deps = {}
        
        # Filtering configuration
        self.exclude_dirs = ['.git', '__pycache__', 'node_modules', '.venv', 'venv']
        self.exclude_patterns = []
        self.filter_dirs = ['archive']
        
        # Display configuration
        self.show_name_column = False
        
        # Load configuration files
        self._load_config()
    
    def _load_config(self):
        """Load configuration from files in order of precedence."""
        config_files = [
            Path.home() / '.config' / 'p' / 'config.toml',
            Path.cwd() / '.p.toml',
            Path.cwd() / 'p.toml'
        ]
        
        for config_file in config_files:
            if config_file.exists():
                self._load_config_file(config_file)
    
    def _load_config_file(self, config_path: Path):
        """Load configuration from a TOML file."""
        if not tomllib:
            return  # Skip if TOML support not available
            
        try:
            with open(config_path, 'rb') as f:
                config_data = tomllib.load(f)
            
            # Update configuration with loaded data
            for key, value in config_data.items():
                if hasattr(self, key):
                    setattr(self, key, value)
                    
        except Exception:
            # Ignore config file errors to maintain robustness
            pass

# Global configuration instance
config = Config()

# Git branch cache to avoid repeated calls
_git_cache = {}

def _parse_branch_from_status_line(line: str) -> Optional[str]:
    """Extract the branch name from a `git status --porcelain --branch`
    '## ...' line. Handles the branch-only form ('## main'), the
    upstream-tracking form ('## main...origin/main [ahead 1]'), the
    no-commits-yet form ('## No commits yet on main'), and detached HEAD
    ('## HEAD (no branch)', returned as None, the caller falls back to
    config.default_git_branch there, same as git branch --show-current's
    empty-output case)."""
    content = line[2:].strip()

    if content.startswith('HEAD (no branch)'):
        return None

    prefix = 'No commits yet on '
    if content.startswith(prefix):
        content = content[len(prefix):]

    # Drop '...upstream' and/or a trailing '[ahead/behind]' if present
    content = content.split('...', 1)[0]
    content = content.split(' [', 1)[0]

    return content.strip() or None

def get_git_branch_and_status(project_path: Union[str, Path]) -> Tuple[Optional[str], str]:
    """Get the current branch and status indicators (M=modified, ?=untracked,
    etc) in a single git call.

    `git status --porcelain --branch` already reports the branch name (and
    ahead/behind state) on its leading '## ...' line, so a separate
    `git branch --show-current` call was redundant, this replaces what used
    to be get_git_branch() and get_git_status() as two independent
    subprocess calls with one.
    """
    project_path_str = str(project_path)
    cache_key = f"{project_path_str}_branch_and_status"

    if cache_key in _git_cache:
        return _git_cache[cache_key]

    branch = None
    status_chars = []
    try:
        result = subprocess.run(
            ['git', 'status', '--porcelain', '--branch'],
            cwd=project_path,
            capture_output=True,
            text=True,
            timeout=config.git_timeout,
            shell=False
        )
        if result.returncode == 0:
            lines = result.stdout.strip().split('\n')
            has_changes = False
            branch_from_line = None

            for line in lines:
                if not line:
                    continue

                # Branch info line starts with ##
                if line.startswith('##'):
                    branch_from_line = _parse_branch_from_status_line(line)
                    # Check if branch is ahead/behind
                    if '[ahead' in line and 'behind' in line:
                        status_chars.append('↕')
                    elif '[ahead' in line:
                        status_chars.append('↑')
                    elif '[behind' in line:
                        status_chars.append('↓')
                    continue

                # File status lines
                if len(line) >= 2:
                    has_changes = True
                    index_status = line[0]
                    work_status = line[1]

                    # Add status characters based on git status format
                    if index_status == 'M' or work_status == 'M':
                        if 'M' not in status_chars:
                            status_chars.append('M')
                    if index_status == 'A' or work_status == 'A':
                        if 'A' not in status_chars:
                            status_chars.append('A')
                    if index_status == 'D' or work_status == 'D':
                        if 'D' not in status_chars:
                            status_chars.append('D')
                    if index_status == '?' or work_status == '?':
                        if '?' not in status_chars:
                            status_chars.append('?')
                    if index_status == 'U' or work_status == 'U':
                        if 'U' not in status_chars:
                            status_chars.append('U')

            # If no changes and no ahead/behind, repo is clean
            if not has_changes and not status_chars:
                status_chars = ['✓']

            # Detached HEAD (or, defensively, no '##' line at all) has no
            # branch name to report; fall back the same way
            # git branch --show-current's empty output used to.
            branch = branch_from_line if branch_from_line is not None else config.default_git_branch

    except (subprocess.TimeoutExpired, FileNotFoundError, subprocess.SubprocessError):
        branch = None
        status_chars = []

    status_str = ''.join(status_chars) if status_chars else ''
    result_pair = (branch, status_str)
    _git_cache[cache_key] = result_pair
    return result_pair

def get_git_branch(project_path: Union[str, Path]) -> Optional[str]:
    """Get the current git branch for a project.

    Thin wrapper over get_git_branch_and_status(); calling both it and
    get_git_status() costs one subprocess call, not two, the result is
    cached under a shared key.
    """
    branch, _ = get_git_branch_and_status(project_path)
    return branch

def get_git_status(project_path: Union[str, Path]) -> str:
    """Get git status indicators (M=modified, ?=untracked, etc) for a project.

    Thin wrapper over get_git_branch_and_status(); calling both it and
    get_git_branch() costs one subprocess call, not two, the result is
    cached under a shared key.
    """
    _, status = get_git_branch_and_status(project_path)
    return status

def normalize_repo_url(url: str) -> str:
    """Convert a git remote URL into a browsable HTTPS URL.

    Handles scp-like syntax (git@host:owner/repo.git) and ssh:// URLs in
    addition to plain https:// remotes, and strips the trailing .git suffix.
    """
    url = url.strip()
    if url.endswith('.git'):
        url = url[:-4]

    # scp-like syntax: git@host:owner/repo
    scp_match = re.match(r'^[\w.-]+@([^:]+):(.+)$', url)
    if scp_match:
        host, path = scp_match.groups()
        return f'https://{host}/{path}'

    # ssh://[user@]host/owner/repo
    if url.startswith('ssh://'):
        ssh_match = re.match(r'^ssh://(?:[^@/]+@)?([^/]+)/(.+)$', url)
        if ssh_match:
            host, path = ssh_match.groups()
            return f'https://{host}/{path}'

    return url

def get_git_remote_url(project_path: Union[str, Path]) -> Optional[str]:
    """Get the project's git remote 'origin' URL, normalized for browser use."""
    project_path_str = str(project_path)
    cache_key = f"{project_path_str}_remote_url"

    if cache_key in _git_cache:
        return _git_cache[cache_key]

    remote_url = None
    try:
        result = subprocess.run(
            ['git', 'config', '--get', 'remote.origin.url'],
            cwd=project_path,
            capture_output=True,
            text=True,
            timeout=config.git_timeout,
            shell=False
        )
        if result.returncode == 0:
            raw_url = result.stdout.strip()
            if raw_url:
                remote_url = normalize_repo_url(raw_url)
    except (subprocess.TimeoutExpired, FileNotFoundError, subprocess.SubprocessError):
        remote_url = None

    _git_cache[cache_key] = remote_url
    return remote_url

def get_git_last_commit_time(project_path: Union[str, Path]) -> Optional[float]:
    """Get the Unix timestamp of the last commit, or None if there isn't one."""
    project_path_str = str(project_path)
    cache_key = f"{project_path_str}_last_commit"

    if cache_key in _git_cache:
        return _git_cache[cache_key]

    last_commit_time = None
    try:
        result = subprocess.run(
            ['git', 'log', '-1', '--format=%ct'],
            cwd=project_path,
            capture_output=True,
            text=True,
            timeout=config.git_timeout,
            shell=False
        )
        if result.returncode == 0:
            output = result.stdout.strip()
            if output:
                last_commit_time = float(output)
    except (subprocess.TimeoutExpired, FileNotFoundError, subprocess.SubprocessError, ValueError):
        last_commit_time = None

    _git_cache[cache_key] = last_commit_time
    return last_commit_time

def _has_python_files(project_path: Path) -> bool:
    """Check if the project contains Python files."""
    try:
        # Check for .py files in common directories
        python_dirs = ['.', 'src', 'lib', 'tests', 'test', 'scripts', 'bin']
        
        for dir_name in python_dirs:
            dir_path = project_path / dir_name
            if dir_path.exists() and dir_path.is_dir():
                # Look for .py files in this directory
                for item in dir_path.iterdir():
                    if item.is_file() and item.suffix == '.py':
                        return True
                        
        # Also check root directory for .py files
        for item in project_path.iterdir():
            if item.is_file() and item.suffix == '.py':
                return True
                
    except (PermissionError, OSError):
        pass
    return False

def _has_python_executables(project_path: Path) -> bool:
    """Check if the project contains executable files with Python shebangs."""
    try:
        # Check common executable locations
        exec_dirs = ['.', 'bin', 'scripts']
        
        for dir_name in exec_dirs:
            dir_path = project_path / dir_name
            if dir_path.exists() and dir_path.is_dir():
                for item in dir_path.iterdir():
                    if item.is_file() and _is_python_executable(item):
                        return True
                        
        # Check root directory for executables
        for item in project_path.iterdir():
            if item.is_file() and _is_python_executable(item):
                return True
                
    except (PermissionError, OSError):
        pass
    return False

def _is_python_executable(file_path: Path) -> bool:
    """Check if a file is a Python executable by examining its shebang."""
    try:
        # Check if file is executable
        if not file_path.stat().st_mode & 0o111:
            return False
            
        # Read first line to check for Python shebang
        with open(file_path, 'r', encoding='utf-8', errors='ignore') as f:
            first_line = f.readline().strip()
            
        python_shebangs = [
            '#!/usr/bin/env python',
            '#!/usr/bin/python',
            '#!/usr/local/bin/python',
            '#!python'
        ]
        
        return any(first_line.startswith(shebang) for shebang in python_shebangs)
        
    except (PermissionError, UnicodeDecodeError, OSError):
        pass
    return False

def extract_project_name(readme_path: Union[str, Path]) -> Optional[str]:
    """Extract project name from README.md file."""
    try:
        with open(readme_path, 'r', encoding='utf-8') as f:
            content = f.read()
        
        # Look for first h1 heading
        match = re.search(r'^#\s+(.+)$', content, re.MULTILINE)
        if match:
            project_name = match.group(1).strip()
            # Remove unicode characters and keep only ASCII printable characters
            project_name = ''.join(char for char in project_name if ord(char) < 128 and char.isprintable())
            # Clean up multiple spaces
            project_name = re.sub(r'\s+', ' ', project_name).strip()
            return project_name if project_name else None
    except (FileNotFoundError, UnicodeDecodeError):
        pass
    return None

def detect_technologies(project_path: Union[str, Path], debug_info: List[Dict] = None) -> List[str]:
    """Detect technologies used in the project."""
    technologies = []
    project_path = Path(project_path)
    
    # Check for common project files
    tech_files = {
        'package.json': ['JS', 'node.js'],
        'requirements.txt': ['Python'],
        'Pipfile': ['Python'],
        'pyproject.toml': ['Python'],
        'setup.py': ['Python'],
        'setup.cfg': ['Python'],
        'tox.ini': ['Python'],
        'pytest.ini': ['Python'],
        '.python-version': ['Python'],
        'Cargo.toml': ['Rust'],
        'go.mod': ['Go'],
        'pom.xml': ['Java', 'Maven'],
        'build.gradle': ['Java', 'Gradle'],
        'composer.json': ['PHP'],
        'Gemfile': ['Ruby'],
        'yarn.lock': ['JS', 'yarn'],
        'package-lock.json': ['JS', 'npm'],
        'Dockerfile': ['Docker'],
        'docker-compose.yml': ['Docker'],
        'docker-compose.yaml': ['Docker'],
        'Makefile': ['Make'],
        'config.toml': ['Hugo'],
        'config.yaml': ['Hugo'],
        'config.yml': ['Hugo'],
        'hugo.toml': ['Hugo'],
        'hugo.yaml': ['Hugo'],
        'hugo.yml': ['Hugo']
    }
    
    # Merge with custom tech files from config
    tech_files.update(config.custom_tech_files)
    
    for filename, techs in tech_files.items():
        if (project_path / filename).exists():
            technologies.extend(techs)
            if debug_info is not None:
                debug_info.append({
                    'source': filename,
                    'type': 'file',
                    'technologies': techs
                })
    
    # Enhanced Python detection
    if not any('Python' in tech for tech in technologies):
        # Check for .py files
        if _has_python_files(project_path):
            technologies.append('Python')
            if debug_info is not None:
                debug_info.append({
                    'source': '*.py files',
                    'type': 'pattern',
                    'technologies': ['Python']
                })
        # Check for executable files with Python shebang
        elif _has_python_executables(project_path):
            technologies.append('Python')
            if debug_info is not None:
                debug_info.append({
                    'source': 'Python executables',
                    'type': 'pattern',
                    'technologies': ['Python']
                })
    
    # Check package.json for React/Vue/etc
    package_json_path = Path(project_path) / 'package.json'
    if package_json_path.exists():
        try:
            with open(package_json_path, 'r', encoding='utf-8') as f:
                package_data = json.load(f)
            
            deps = {**package_data.get('dependencies', {}), **package_data.get('devDependencies', {})}
            
            # Default package dependencies
            package_deps = {
                'react': 'react',
                'vue': 'vue', 
                'angular': 'angular',
                'typescript': 'typescript'
            }
            
            # Merge with custom package dependencies from config
            package_deps.update(config.custom_package_deps)
            
            for dep_name, tech_name in package_deps.items():
                if dep_name in deps:
                    technologies.append(tech_name)
                    if debug_info is not None:
                        debug_info.append({
                            'source': f'package.json dependency: {dep_name}',
                            'type': 'dependency',
                            'technologies': [tech_name]
                        })
                    
        except (json.JSONDecodeError, KeyError, UnicodeDecodeError):
            # Malformed JSON or encoding issues
            pass
    
    # Check for static website (index.html without other script technologies)
    index_html_path = Path(project_path) / 'index.html'
    if index_html_path.exists() and not technologies:
        # Only add "static website" if no other technologies detected
        technologies.append('static website')
        if debug_info is not None:
            debug_info.append({
                'source': 'index.html',
                'type': 'file',
                'technologies': ['static website']
            })
    
    # If no technologies detected but this is a valid project directory, mark as n/a
    if not technologies and _is_empty_or_planning_project(project_path):
        technologies.append('n/a')
        if debug_info is not None:
            debug_info.append({
                'source': 'empty/planning project',
                'type': 'inference',
                'technologies': ['n/a']
            })
    
    return list(dict.fromkeys(technologies))  # Remove duplicates while preserving order

def _is_empty_or_planning_project(project_path: Path) -> bool:
    """Check if this appears to be a new/empty project or planning stage project."""
    try:
        # Check if it has basic project structure but no code yet
        has_readme = (project_path / 'README.md').exists() or (project_path / 'readme.md').exists()
        has_git = (project_path / '.git').exists()
        
        # If it has README or git but no detectable technology, it's likely a new project
        if has_readme or has_git:
            # Make sure it doesn't have any actual code files
            if not _has_any_code_files(project_path):
                return True
                
        # Check for common planning/documentation-only indicators
        planning_files = [
            'TODO.md', 'todo.md', 'TODOS.md',
            'PLANNING.md', 'planning.md',
            'DESIGN.md', 'design.md',
            'NOTES.md', 'notes.md',
            'IDEAS.md', 'ideas.md',
            'ROADMAP.md', 'roadmap.md',
            'SPEC.md', 'spec.md'
        ]
        
        has_planning_files = any((project_path / filename).exists() for filename in planning_files)
        
        # If it has planning files but no code, it's in planning stage
        if has_planning_files and not _has_any_code_files(project_path):
            return True
            
    except (PermissionError, OSError):
        pass
        
    return False

def _has_any_code_files(project_path: Path) -> bool:
    """Check if directory contains any code files."""
    try:
        # Common code file extensions
        code_extensions = {
            '.py', '.js', '.ts', '.jsx', '.tsx', '.rs', '.go', '.java', '.cpp', '.c', 
            '.php', '.rb', '.swift', '.kt', '.scala', '.clj', '.cs', '.fs', '.vb',
            '.sh', '.bash', '.zsh', '.fish', '.ps1', '.bat', '.cmd'
        }
        
        # Common directories to check
        dirs_to_check = ['.', 'src', 'lib', 'app', 'scripts', 'bin', 'test', 'tests']
        
        for dir_name in dirs_to_check:
            dir_path = project_path / dir_name
            if dir_path.exists() and dir_path.is_dir():
                for item in dir_path.iterdir():
                    if item.is_file() and item.suffix.lower() in code_extensions:
                        return True
                        
    except (PermissionError, OSError):
        pass

    return False

def _has_tests(project_path: Path) -> bool:
    """Check for a tests directory with code files, a pytest config marker,
    or test_*/​*_test source files in the project root. Cheap heuristic, not
    exhaustive, see HEALTH.md."""
    code_extensions = {
        '.py', '.js', '.ts', '.jsx', '.tsx', '.rs', '.go', '.java', '.cpp', '.c',
        '.php', '.rb', '.swift', '.kt', '.scala', '.clj', '.cs', '.fs', '.vb'
    }

    try:
        for dir_name in ('test', 'tests'):
            dir_path = project_path / dir_name
            if dir_path.exists() and dir_path.is_dir():
                for item in dir_path.iterdir():
                    if item.is_file() and item.suffix.lower() in code_extensions:
                        return True

        if (project_path / 'pytest.ini').exists():
            return True

        for fname in ('setup.cfg', 'pyproject.toml'):
            config_path = project_path / fname
            if config_path.exists():
                content = config_path.read_text(encoding='utf-8', errors='ignore')
                if '[tool:pytest]' in content or '[tool.pytest' in content:
                    return True

        for item in project_path.iterdir():
            if item.is_file() and item.suffix.lower() in code_extensions:
                stem = item.stem.lower()
                if stem.startswith('test_') or stem.endswith('_test'):
                    return True

    except (PermissionError, OSError, UnicodeDecodeError):
        pass

    return False

def _has_ci_config(project_path: Path) -> bool:
    """Check for CI configuration files from common providers."""
    try:
        workflows_dir = project_path / '.github' / 'workflows'
        if workflows_dir.is_dir():
            if any(workflows_dir.glob('*.yml')) or any(workflows_dir.glob('*.yaml')):
                return True

        for fname in ('.gitlab-ci.yml', 'Jenkinsfile'):
            if (project_path / fname).exists():
                return True

        if (project_path / '.circleci' / 'config.yml').exists():
            return True

    except (PermissionError, OSError):
        pass

    return False

def _has_license(project_path: Path) -> bool:
    """Check for a LICENSE file in the project root.

    Root-only by design (v1): a subproject inside a monorepo that inherits
    a parent LICENSE will score this signal as absent. See HEALTH.md's open
    questions.
    """
    return any((project_path / fname).exists() for fname in ('LICENSE', 'LICENSE.md', 'COPYING'))

def _has_real_readme(project_path: Path) -> bool:
    """Check for a README with more than a title line."""
    readme_path = project_path / 'README.md'
    if not readme_path.exists():
        readme_path = project_path / 'readme.md'
        if not readme_path.exists():
            return False

    try:
        content = readme_path.read_text(encoding='utf-8', errors='ignore')
        non_blank_lines = [line for line in content.split('\n') if line.strip()]
        return len(non_blank_lines) > 3
    except (OSError, UnicodeDecodeError):
        return False

def count_structured_items(content: str) -> Dict[str, int]:
    """Count top-level unordered list items in markdown content with enhanced completion detection."""
    items = {'open': 0, 'completed': 0, 'total': 0}
    
    for line in content.split('\n'):
        # Only match top-level unordered list items (no leading whitespace)
        if re.match(r'^[-*+]\s+', line):
            items['total'] += 1
            
            # Enhanced completion detection
            is_completed = False
            
            # Method 1: Checkbox patterns [x] or [X]
            if re.search(r'\[x\]', line, re.IGNORECASE):
                is_completed = True
            
            # Method 2: Strikethrough patterns ~text~ (entire line or significant portion)
            elif re.search(r'~[^~\n]+~', line):
                is_completed = True
            
            # Method 3: Emphasis completion patterns *completed*, **done**, etc.
            elif re.search(r'\*\s*(completed?|done|finished?)\s*\*', line, re.IGNORECASE):
                is_completed = True
            
            # Method 4: Check mark or other completion indicators at start of item text
            elif re.search(r'^[-*+]\s+[✓✅☑️]\s*', line):
                is_completed = True
            
            # Method 5: Explicit completion words at the end in parentheses
            elif re.search(r'\(\s*(completed?|done|finished?)\s*\)$', line, re.IGNORECASE):
                is_completed = True
            
            if is_completed:
                items['completed'] += 1
            else:
                items['open'] += 1
    
    return items

def extract_issue_metadata(content: str) -> Dict[str, any]:
    """Extract priority, labels, and severity from issue content."""
    metadata = {
        'priority_counts': {'high': 0, 'medium': 0, 'low': 0},
        'labels': set(),
        'severity_score': 0
    }
    
    priority_patterns = {
        'high': re.compile(r'\b(urgent|critical|high priority|p0|p1)\b', re.IGNORECASE),
        'medium': re.compile(r'\b(medium priority|normal priority|p2)\b', re.IGNORECASE),
        'low': re.compile(r'\b(low priority|minor|p3|p4)\b', re.IGNORECASE)
    }
    
    # Extract labels from markdown: <!-- labels: bug, ui, frontend -->
    label_pattern = re.compile(r'<!--\s*labels?:\s*([^-->]+)\s*-->', re.IGNORECASE)
    
    for line in content.split('\n'):
        # Check for priority keywords
        for priority, pattern in priority_patterns.items():
            if pattern.search(line):
                metadata['priority_counts'][priority] += 1
        
        # Extract labels
        label_match = label_pattern.search(line)
        if label_match:
            labels = [l.strip() for l in label_match.group(1).split(',')]
            metadata['labels'].update(labels)
    
    # Calculate weighted severity score
    metadata['severity_score'] = (
        metadata['priority_counts']['high'] * 100 +
        metadata['priority_counts']['medium'] * 10 +
        metadata['priority_counts']['low'] * 1
    )
    
    return metadata

def scan_inline_todos(project_path: Path, debug_info: List[Dict] = None) -> Dict[str, int]:
    """Find TODO/FIXME comments in code files."""
    patterns = {
        'todo': re.compile(r'(//|#|<!--|\*|/\*)\s*TODO\b', re.IGNORECASE),
        'fixme': re.compile(r'(//|#|<!--|\*|/\*)\s*FIXME\b', re.IGNORECASE),
        'bug': re.compile(r'(//|#|<!--|\*|/\*)\s*BUG\b', re.IGNORECASE),
        'hack': re.compile(r'(//|#|<!--|\*|/\*)\s*HACK\b', re.IGNORECASE)
    }
    
    counts = {'todo': 0, 'fixme': 0, 'bug': 0, 'hack': 0}
    code_extensions = {'.py', '.js', '.ts', '.jsx', '.tsx', '.java', '.cpp', '.c', '.go', '.rs', 
                      '.php', '.rb', '.swift', '.kt', '.scala', '.clj', '.cs', '.fs', '.vb',
                      '.sh', '.bash', '.zsh', '.fish', '.html', '.css', '.scss', '.sass'}
    
    try:
        for file_path in project_path.rglob('*'):
            if (file_path.is_file() and 
                file_path.suffix.lower() in code_extensions and
                not any(excluded in str(file_path) for excluded in config.exclude_dirs)):
                
                try:
                    content = file_path.read_text(encoding='utf-8', errors='ignore')
                    file_counts = {}
                    
                    for pattern_type, pattern in patterns.items():
                        matches = pattern.findall(content)
                        count = len(matches)
                        counts[pattern_type] += count
                        if count > 0:
                            file_counts[pattern_type] = count
                    
                    if debug_info is not None and file_counts:
                        relative_path = file_path.relative_to(project_path)
                        debug_info.append({
                            'file': str(relative_path),
                            'inline_counts': file_counts,
                            'type': 'inline'
                        })
                        
                except (PermissionError, UnicodeDecodeError, OSError):
                    pass
    except (PermissionError, OSError):
        pass
    
    return counts

def count_items_in_files(project_path: Union[str, Path], file_patterns: List[str], 
                        subfolders: List[str], extensions: List[str], debug_info: List[Dict] = None) -> Dict[str, any]:
    """Count structured items in files matching given patterns with enhanced metrics."""
    project_path = Path(project_path)
    total_metrics = {
        'items': {'open': 0, 'completed': 0, 'total': 0},
        'lines': 0,
        'priority_counts': {'high': 0, 'medium': 0, 'low': 0},
        'severity_score': 0,
        'labels': set()
    }
    
    def scan_directory(dir_path):
        """Recursively scan a directory for matching files."""
        metrics = {
            'items': {'open': 0, 'completed': 0, 'total': 0},
            'lines': 0,
            'priority_counts': {'high': 0, 'medium': 0, 'low': 0},
            'severity_score': 0,
            'labels': set()
        }
        
        try:
            for item in dir_path.iterdir():
                if item.is_file():
                    name = item.name.upper()
                    
                    # Skip image files - common image extensions
                    image_extensions = {'.PNG', '.JPG', '.JPEG', '.GIF', '.BMP', '.TIFF', '.TIF', 
                                       '.WEBP', '.SVG', '.ICO', '.HEIC', '.HEIF', '.RAW',
                                       '.AVIF', '.JFIF', '.EPS', '.WEBM', '.MP4', '.AVI', '.MOV',
                                       '.PDF', '.APNG', '.FLIF', '.XBM', '.XPM', '.DDS', '.TGA'}
                    if any(name.endswith(ext) for ext in image_extensions):
                        continue
                    
                    # Check if filename contains any of the patterns
                    if any(pattern in name for pattern in file_patterns):
                        # Check if it has an allowed extension
                        if any(name.endswith(ext.upper()) for ext in extensions) or \
                           ('.' not in name and '' in extensions):
                            try:
                                content = item.read_text(encoding='utf-8', errors='ignore')
                                file_lines = sum(1 for _ in content.split('\n'))
                                
                                # Count structured items
                                item_counts = count_structured_items(content)
                                
                                # Extract metadata
                                metadata = extract_issue_metadata(content)
                                
                                # Update metrics
                                metrics['lines'] += file_lines
                                for key in item_counts:
                                    metrics['items'][key] += item_counts[key]
                                for priority in metadata['priority_counts']:
                                    metrics['priority_counts'][priority] += metadata['priority_counts'][priority]
                                metrics['severity_score'] += metadata['severity_score']
                                metrics['labels'].update(metadata['labels'])
                                
                                if debug_info is not None:
                                    relative_path = item.relative_to(project_path)
                                    debug_info.append({
                                        'file': str(relative_path),
                                        'lines': file_lines,
                                        'items': item_counts,
                                        'metadata': {
                                            'priority_counts': metadata['priority_counts'],
                                            'severity_score': metadata['severity_score'],
                                            'labels': list(metadata['labels'])
                                        },
                                        'type': 'structured'
                                    })
                            except (PermissionError, UnicodeDecodeError):
                                pass
        except PermissionError:
            pass
        return metrics
    
    # Scan root directory
    root_metrics = scan_directory(project_path)
    for key in total_metrics:
        if key == 'items':
            for subkey in total_metrics[key]:
                total_metrics[key][subkey] += root_metrics[key][subkey]
        elif key == 'priority_counts':
            for priority in total_metrics[key]:
                total_metrics[key][priority] += root_metrics[key][priority]
        elif key == 'labels':
            total_metrics[key].update(root_metrics[key])
        else:
            total_metrics[key] += root_metrics[key]
    
    # Scan specific subfolders
    for subfolder in subfolders:
        subfolder_path = project_path / subfolder
        if subfolder_path.exists() and subfolder_path.is_dir():
            subfolder_metrics = scan_directory(subfolder_path)
            for key in total_metrics:
                if key == 'items':
                    for subkey in total_metrics[key]:
                        total_metrics[key][subkey] += subfolder_metrics[key][subkey]
                elif key == 'priority_counts':
                    for priority in total_metrics[key]:
                        total_metrics[key][priority] += subfolder_metrics[key][priority]
                elif key == 'labels':
                    total_metrics[key].update(subfolder_metrics[key])
                else:
                    total_metrics[key] += subfolder_metrics[key]
    
    return total_metrics

def count_todo_items(project_path: Union[str, Path], debug_info: List[Dict] = None) -> Dict[str, any]:
    """Count TODO items using enhanced structured parsing and inline scanning."""
    # Get structured TODO items from dedicated files
    structured_metrics = count_items_in_files(project_path, config.todo_file_patterns, 
                                            config.todo_subfolders, config.todo_extensions, debug_info)
    
    # Get inline TODOs from code files
    inline_counts = scan_inline_todos(project_path, debug_info)
    
    # Combine metrics
    combined_metrics = {
        'structured': structured_metrics,
        'inline': inline_counts,
        'total_items': structured_metrics['items']['total'] + sum(inline_counts.values()),
        'total_lines': structured_metrics['lines'],
        'severity_score': structured_metrics['severity_score'] + (inline_counts['fixme'] * 50) + (inline_counts['bug'] * 75),
        'priority_counts': structured_metrics['priority_counts'].copy(),
        'labels': structured_metrics['labels'].copy()
    }
    
    return combined_metrics

def count_issue_items(project_path: Union[str, Path], debug_info: List[Dict] = None) -> Dict[str, any]:
    """Count issue items using enhanced structured parsing."""
    return count_items_in_files(project_path, config.issue_file_patterns, 
                               config.issue_subfolders, config.issue_extensions, debug_info)

def count_ideas_items(project_path: Union[str, Path], debug_info: List[Dict] = None) -> Dict[str, any]:
    """Count ideas items using enhanced structured parsing."""
    return count_items_in_files(project_path, config.ideas_file_patterns, 
                               config.ideas_subfolders, config.ideas_extensions, debug_info)

def count_todo_lines(project_path: Union[str, Path], debug_info: List[Dict] = None) -> int:
    """Legacy function for backward compatibility - count lines in TODO files."""
    metrics = count_todo_items(project_path, debug_info)
    return metrics['total_lines']

def count_issue_lines(project_path: Union[str, Path], debug_info: List[Dict] = None) -> int:
    """Legacy function for backward compatibility - count lines in issue files."""
    metrics = count_issue_items(project_path, debug_info)
    return metrics['lines']

def count_ideas_lines(project_path: Union[str, Path], debug_info: List[Dict] = None) -> int:
    """Legacy function for backward compatibility - count lines in ideas files."""
    metrics = count_ideas_items(project_path, debug_info)
    return metrics['lines']

def calculate_linear_decay_score(timestamp: Union[int, float, None], window_days: Union[int, float], max_points: Union[int, float]) -> int:
    """Score a point value that decays linearly from max_points (right now)
    to 0 at window_days out. Shared by importance's recency score and
    health's commit-recency signal, kept in one place so a change to the
    decay shape (or a clamping edge case fix) only has to happen once."""
    if not timestamp:
        return 0

    days_since = (datetime.now().timestamp() - timestamp) / 86400
    if days_since < 0:
        days_since = 0
    if days_since >= window_days:
        return 0

    decay_ratio = 1 - (days_since / window_days)
    return round(max_points * decay_ratio)

def calculate_recency_score(mod_time: Union[int, float, None]) -> int:
    """Score based on how recently a project was modified.

    Decays linearly from recency_score_max (modified today) to 0 at
    recency_score_days out. Exists so actively-modified projects still
    surface in importance sort even when they have no TODO.md, ISSUES.md,
    or IDEAS.md tracked (so the rest of the score would otherwise be 0).
    """
    return calculate_linear_decay_score(mod_time, config.recency_score_days, config.recency_score_max)

def calculate_importance_score(project: Dict[str, Union[str, int, float, Path, List[str], None]]) -> int:
    """Calculate importance score based on enhanced issue and TODO metrics."""
    score = 0
    
    # Enhanced issue scoring using severity and priority
    if 'issue_metrics' in project and project['issue_metrics']:
        issue_metrics = project['issue_metrics']
        # Base score from issue severity
        score += issue_metrics['severity_score'] * 10
        # Additional score for open items
        score += issue_metrics['items']['open'] * 500
        # High priority items get extra weight
        score += issue_metrics['priority_counts']['high'] * 200
        score += issue_metrics['priority_counts']['medium'] * 50
    else:
        # Fallback to legacy line count
        score += project.get('issue_lines', 0) * 1000
    
    # Git status: non-clean repos need attention
    if project['git_status'] and project['git_status'] != '✓':
        score += 100
    
    # Enhanced TODO scoring
    if 'todo_metrics' in project and project['todo_metrics']:
        todo_metrics = project['todo_metrics']
        # Score based on TODO severity
        score += todo_metrics['severity_score']
        # Additional score for total items
        score += todo_metrics['total_items'] * 5
        # Inline FIXMEs and BUGs are more urgent
        score += todo_metrics['inline'].get('fixme', 0) * 25
        score += todo_metrics['inline'].get('bug', 0) * 40
    else:
        # Fallback to legacy line count
        score += project.get('todo_lines', 0) * 10

    # Recency: keeps recently-active projects visible even when they carry
    # no tracked TODOs/issues/ideas. Prefer the last commit time over the
    # project directory's own mtime: editing a tracked file doesn't update a
    # directory's mtime on most filesystems (only adding/removing/renaming a
    # direct child does), so directory mtime alone badly undercounts routine
    # editing in a git-tracked project. Falls back to directory mtime for
    # projects with no git history.
    recency_reference = project.get('last_commit_time') or project.get('mod_time')
    score += calculate_recency_score(recency_reference)

    return score

def calculate_health_score(project_path: Union[str, Path], project: Dict) -> Dict[str, Union[int, bool, Dict]]:
    """Calculate a project health score (0-100) from cheap, local signals.

    Health is deliberately separate from importance: importance measures
    urgency (open issues, uncommitted changes, TODO density); health
    measures structural maintainability (tests, CI, license, docs, a
    backed-up remote, recent activity). A project can be high-importance
    and high-health (active, well-maintained, with a backlog) or
    low-importance and low-health (quiet because it's abandoned, not
    because it's done). See HEALTH.md for the full spec.
    """
    project_path = Path(project_path)
    weights = {**DEFAULT_HEALTH_WEIGHTS, **config.health_weights}

    signal_hits = {
        'tests': _has_tests(project_path),
        'ci': _has_ci_config(project_path),
        'license': _has_license(project_path),
        'readme': _has_real_readme(project_path),
        'remote': bool(project.get('repo_url')),
    }
    signal_points = {name: (weights.get(name, 0) if hit else 0) for name, hit in signal_hits.items()}

    # Reuse the pre-fetched value if get_project_info already populated it
    # (the normal path); fall back to a direct lookup for direct/test calls.
    last_commit_time = project.get('last_commit_time')
    if 'last_commit_time' not in project:
        last_commit_time = get_git_last_commit_time(project_path)
    recency_weight = weights.get('recency', 0)
    signal_points['recency'] = calculate_linear_decay_score(last_commit_time, config.health_recency_days, recency_weight)

    # Stagnation penalty: known open work (tracked TODOs or issues) with no
    # recent commits. A specific worse-than-quiet failure mode, not just a
    # missing-points case, see HEALTH.md. Uses open TODO count (structured
    # open items + inline comments, which have no completion tracking so
    # are always "open"), not total_items, which would count checked-off
    # TODO.md items as open work and wrongly stagnation-penalize a finished,
    # quiet project.
    issue_metrics = project.get('issue_metrics')
    todo_metrics = project.get('todo_metrics')
    todo_open = 0
    if todo_metrics:
        todo_open = todo_metrics['structured']['items']['open'] + sum(todo_metrics['inline'].values())
    has_open_work = bool(
        (issue_metrics and issue_metrics['items']['open'] > 0) or
        todo_open > 0
    )

    stagnant = False
    if has_open_work and last_commit_time is not None:
        days_since_commit = (datetime.now().timestamp() - last_commit_time) / 86400
        stagnant = days_since_commit >= config.health_stagnant_days

    stagnation_penalty = weights.get('stagnation_penalty', 0) if stagnant else 0

    score = sum(signal_points.values()) - stagnation_penalty
    score = max(0, min(100, score))

    return {
        'score': score,
        'signal_hits': signal_hits,
        'signal_points': signal_points,
        'signal_weights': {name: weights.get(name, 0) for name in signal_points},
        'stagnant': stagnant,
        'stagnation_penalty': stagnation_penalty,
    }

def get_project_info(project_path: Union[str, Path], collect_debug: bool = False, scan_root: Union[str, Path, None] = None) -> Dict[str, Union[str, int, float, Path, List[str], None]]:
    """Get comprehensive information about a project."""
    project_path = Path(project_path)
    
    # Calculate folder name relative to scan root if provided
    if scan_root is not None:
        scan_root = Path(scan_root)
        try:
            folder_name = str(project_path.relative_to(scan_root))
            # Replace "." with actual directory name for better UX
            if folder_name == ".":
                folder_name = project_path.name
        except ValueError:
            # Fallback if project_path is not relative to scan_root
            folder_name = project_path.name
    else:
        folder_name = project_path.name
    
    # Get project name from README
    readme_path = project_path / 'README.md'
    project_name = extract_project_name(readme_path) or folder_name
    
    # Get git branch+status (one call), remote URL, and last commit time
    git_branch, git_status = get_git_branch_and_status(project_path)
    repo_url = get_git_remote_url(project_path)
    last_commit_time = get_git_last_commit_time(project_path)
    
    # Initialize debug info collections
    tech_debug = [] if collect_debug else None
    todo_debug = [] if collect_debug else None
    issue_debug = [] if collect_debug else None
    ideas_debug = [] if collect_debug else None
    
    # Detect technologies
    technologies = detect_technologies(project_path, tech_debug)
    
    # Enhanced TODO, issue, and ideas metrics
    todo_metrics = count_todo_items(project_path, todo_debug)
    issue_metrics = count_issue_items(project_path, issue_debug)
    ideas_metrics = count_ideas_items(project_path, ideas_debug)
    
    # Legacy line counts for backward compatibility
    todo_lines = todo_metrics['total_lines']
    issue_lines = issue_metrics['lines']
    ideas_lines = ideas_metrics['lines']
    
    # Get modification times
    try:
        mod_time = project_path.stat().st_mtime
        create_time = project_path.stat().st_ctime
    except OSError:
        mod_time = create_time = 0
    
    project_data = {
        'folder': folder_name,
        'name': project_name,
        'branch': git_branch,
        'git_status': git_status,
        'repo_url': repo_url,
        'last_commit_time': last_commit_time,
        'technologies': technologies,
        'todo_lines': todo_lines,
        'issue_lines': issue_lines,
        'ideas_lines': ideas_lines,
        'todo_metrics': todo_metrics,
        'issue_metrics': issue_metrics,
        'ideas_metrics': ideas_metrics,
        'mod_time': mod_time,
        'create_time': create_time,
        'path': project_path
    }
    
    # Add debug information if requested
    if collect_debug:
        project_data['debug'] = {
            'technologies': tech_debug,
            'todos': todo_debug,
            'issues': issue_debug,
            'ideas': ideas_debug
        }
    
    # Calculate importance score
    project_data['importance_score'] = calculate_importance_score(project_data)

    # Calculate health score (see HEALTH.md)
    health_metrics = calculate_health_score(project_path, project_data)
    project_data['health_metrics'] = health_metrics
    project_data['health_score'] = health_metrics['score']

    return project_data

def is_project_directory(path: Union[str, Path]) -> bool:
    """Determine if a directory contains a project."""
    path = Path(path)
    
    # Check for common project indicators
    indicators = [
        'README.md', 'readme.md',
        'package.json',
        'requirements.txt', 'Pipfile', 'pyproject.toml', 'setup.py', 'setup.cfg',
        'Cargo.toml',
        'go.mod',
        'pom.xml', 'build.gradle',
        '.git',
        # Planning/documentation indicators
        'TODO.md', 'TODOS.md', 'PLANNING.md', 'DESIGN.md'
    ]
    
    # First check for explicit project indicators
    if any((path / indicator).exists() for indicator in indicators):
        return True
    
    # Fallback: check if directory contains significant code files
    return _has_significant_code_files(path)

def _has_significant_code_files(path: Path) -> bool:
    """Check if directory contains significant code files that indicate a project."""
    try:
        # Check for Python files
        if _has_python_files(path):
            return True
            
        # Check for Python executables with shebangs
        if _has_python_executables(path):
            return True
            
        # Check for other common code file extensions
        code_extensions = {'.js', '.ts', '.jsx', '.tsx', '.rs', '.go', '.java', '.cpp', '.c', '.php', '.rb'}
        
        for item in path.iterdir():
            if item.is_file() and item.suffix in code_extensions:
                return True
                
        # Check in common code directories
        for subdir_name in ['src', 'lib', 'app']:
            subdir = path / subdir_name
            if subdir.exists() and subdir.is_dir():
                for item in subdir.iterdir():
                    if item.is_file() and item.suffix in code_extensions:
                        return True
                        
    except (PermissionError, OSError):
        pass
        
    return False

def scan_projects(root_path: Union[str, Path], depth: int = 0, collect_debug: bool = False, scan_root: Union[str, Path, None] = None) -> List[Dict[str, Union[str, int, float, Path, List[str], None]]]:
    """Scan for projects in the given directory with depth limiting and filtering."""
    root_path = Path(root_path)
    projects = []
    
    # Set scan_root to root_path if not provided (first call)
    if scan_root is None:
        scan_root = root_path
        # Check if the root directory itself is a project
        if is_project_directory(root_path):
            projects.append(get_project_info(root_path, collect_debug, scan_root))
    
    # Check depth limit
    if depth > config.max_scan_depth:
        return projects
    
    try:
        for item in root_path.iterdir():
            # Skip hidden directories and excluded directories
            if item.name.startswith('.') or item.name in config.exclude_dirs:
                continue
                
            # Skip if matches exclude patterns
            if any(pattern in item.name for pattern in config.exclude_patterns):
                continue
                
            # Skip if matches filter directories
            if item.name in config.filter_dirs:
                continue
                
            if item.is_dir():
                if is_project_directory(item):
                    projects.append(get_project_info(item, collect_debug, scan_root))
                else:
                    # Recursively scan subdirectories if not a project
                    projects.extend(scan_projects(item, depth + 1, collect_debug, scan_root))
    except PermissionError:
        print(f"Permission denied accessing {root_path}", file=sys.stderr)
    
    return projects

def format_todo_text(project: Dict) -> str:
    """Format a project's TODO count as 'inline/total'."""
    todo_metrics = project.get('todo_metrics')
    if todo_metrics:
        inline_total = sum(todo_metrics['inline'].values()) if todo_metrics.get('inline') else 0
        return f"{inline_total}/{todo_metrics['total_items']}"
    return str(project.get('todo_lines', 0))

def format_issue_text(project: Dict) -> str:
    """Format a project's issue count as 'open/total'."""
    issue_metrics = project.get('issue_metrics')
    if issue_metrics:
        return f"{issue_metrics['items']['open']}/{issue_metrics['items']['total']}"
    return str(project.get('issue_lines', 0))

def format_ideas_text(project: Dict) -> str:
    """Format a project's ideas count as 'open/total'."""
    ideas_metrics = project.get('ideas_metrics')
    if ideas_metrics:
        return f"{ideas_metrics['items']['open']}/{ideas_metrics['items']['total']}"
    return str(project.get('ideas_lines', 0))

def format_health_text(project: Dict) -> str:
    """Format a project's health score, or '-' if it wasn't computed."""
    health_metrics = project.get('health_metrics')
    if health_metrics:
        return str(health_metrics['score'])
    return '-'

def _fit_widths_to_budget(natural_widths: List[int], budget: int, min_width: int) -> List[int]:
    """Shrink a list of column widths to fit within budget, one character at a
    time from whichever column is currently widest, without taking any column
    below min_width. Caller must ensure budget >= min_width * len(natural_widths)."""
    widths = list(natural_widths)
    while sum(widths) > budget:
        candidates = [i for i, w in enumerate(widths) if w > min_width]
        if not candidates:
            break
        widest_idx = max(candidates, key=lambda i: widths[i])
        widths[widest_idx] -= 1
    return widths

def calculate_column_widths(projects, show_name=False) -> Optional[List[int]]:
    """Calculate optimal column widths for the table.

    Columns fall into two groups when the table needs to shrink to fit the
    terminal: 'fixed' columns (Git, #todo, #issue, Health) are short,
    bounded-format counts where truncation hides real data, so they're sized
    to their natural content and left alone. 'Elastic' columns (Project/Name,
    Branch, Stack) are free-text and absorb the shrink, in proportion to how
    much natural width they need, down to config.min_column_width each.

    Ideas doesn't get a default-table column, see TODO_COLUMN_HEADER's
    comment, it's still scanned and scored, just not displayed here.

    Returns None if even the fixed columns plus a minimum-width elastic
    column each can't fit the terminal, signalling the caller to fall back
    to a non-tabular layout.
    """
    # Get terminal width
    terminal_width = shutil.get_terminal_size().columns

    # Minimum widths for headers (conditionally include Name column)
    if show_name:
        widths = [len("Name"), len("Project"), len("Branch"), len("Git"), len("Stack"), len(TODO_COLUMN_HEADER), len(ISSUE_COLUMN_HEADER), len("Health")]
        elastic_indices = [0, 1, 2, 4]  # Name, Project, Branch, Stack
        fixed_indices = [3, 5, 6, 7]    # Git, #todo, #issue, Health
    else:
        widths = [len("Project"), len("Branch"), len("Git"), len("Stack"), len(TODO_COLUMN_HEADER), len(ISSUE_COLUMN_HEADER), len("Health")]
        elastic_indices = [0, 1, 3]     # Project, Branch, Stack
        fixed_indices = [2, 4, 5, 6]    # Git, #todo, #issue, Health

    for project in projects:
        col_idx = 0

        if show_name:
            # Project name - cap at configured length
            project_name = project['name']
            widths[col_idx] = max(widths[col_idx], min(len(project_name), config.max_project_name_length))
            col_idx += 1

        # Folder name - cap at configured length
        folder_name = project['folder']
        widths[col_idx] = max(widths[col_idx], min(len(folder_name), config.max_folder_name_length))
        col_idx += 1

        # Branch
        branch_text = project['branch'] or ""
        widths[col_idx] = max(widths[col_idx], len(branch_text))
        col_idx += 1

        # Git status - keep it minimal (4 characters should be enough)
        status_text = project['git_status'] or ""
        widths[col_idx] = max(widths[col_idx], min(len(status_text), 4))
        col_idx += 1

        # Technologies
        tech_text = ', '.join(project['technologies']) if project['technologies'] else ""
        widths[col_idx] = max(widths[col_idx], len(tech_text))
        col_idx += 1

        # #todo, #issue, and Health
        widths[col_idx] = max(widths[col_idx], len(format_todo_text(project)))
        col_idx += 1
        widths[col_idx] = max(widths[col_idx], len(format_issue_text(project)))
        col_idx += 1
        widths[col_idx] = max(widths[col_idx], len(format_health_text(project)))

    # Enforce maximum widths
    if show_name:
        widths[0] = min(widths[0], config.max_project_name_length)
        widths[1] = min(widths[1], config.max_folder_name_length)
    else:
        widths[0] = min(widths[0], config.max_folder_name_length)

    # Calculate table overhead (borders and padding)
    table_overhead = len(widths) * 3 + 1  # │ col │ col │ etc
    available_width = terminal_width - table_overhead

    total_width = sum(widths)
    if total_width <= available_width:
        return widths

    # Table's too wide. Fixed columns (short, bounded counts) keep their
    # natural width; elastic columns (free text) absorb the shrink.
    fixed_total = sum(widths[i] for i in fixed_indices)
    elastic_natural = [widths[i] for i in elastic_indices]
    remaining_for_elastic = available_width - fixed_total

    if remaining_for_elastic < config.min_column_width * len(elastic_indices):
        # Even fixed columns plus minimum-width elastic columns don't fit.
        return None

    fitted_elastic = _fit_widths_to_budget(elastic_natural, remaining_for_elastic, config.min_column_width)
    for offset, idx in enumerate(elastic_indices):
        widths[idx] = fitted_elastic[offset]

    return widths

def format_table_row(project, widths, show_name=False):
    """Format a single project as a table row."""
    col_idx = 0
    columns = []
    
    if show_name:
        # Project name
        project_name = project['name']
        if len(project_name) > widths[col_idx]:
            project_name = project_name[:widths[col_idx]-1] + "…"
        columns.append(f" {project_name:<{widths[col_idx]}} ")
        col_idx += 1
    
    # Folder name
    folder_name = project['folder']
    if len(folder_name) > widths[col_idx]:
        folder_name = folder_name[:widths[col_idx]-1] + "…"
    columns.append(f" {folder_name:<{widths[col_idx]}} ")
    col_idx += 1
    
    # Branch
    branch_text = project['branch'] or ""
    if len(branch_text) > widths[col_idx]:
        branch_text = branch_text[:widths[col_idx]-1] + "…"
    columns.append(f" {branch_text:<{widths[col_idx]}} ")
    col_idx += 1
    
    # Git status
    status_text = project['git_status'] or ""
    if len(status_text) > widths[col_idx]:
        status_text = status_text[:widths[col_idx]-1] + "…"
    columns.append(f" {status_text:<{widths[col_idx]}} ")
    col_idx += 1
    
    # Technologies
    tech_text = ', '.join(project['technologies']) if project['technologies'] else ""
    if len(tech_text) > widths[col_idx]:
        tech_text = tech_text[:widths[col_idx]-1] + "…"
    columns.append(f" {tech_text:<{widths[col_idx]}} ")
    col_idx += 1
    
    # #todo
    todo_text = format_todo_text(project)
    if len(todo_text) > widths[col_idx]:
        todo_text = todo_text[:widths[col_idx]-1] + "…"
    columns.append(f" {todo_text:<{widths[col_idx]}} ")
    col_idx += 1

    # #issue
    issue_text = format_issue_text(project)
    if len(issue_text) > widths[col_idx]:
        issue_text = issue_text[:widths[col_idx]-1] + "…"
    columns.append(f" {issue_text:<{widths[col_idx]}} ")
    col_idx += 1

    # Health
    health_text = format_health_text(project)
    if len(health_text) > widths[col_idx]:
        health_text = health_text[:widths[col_idx]-1] + "…"
    columns.append(f" {health_text:<{widths[col_idx]}} ")

    return "│" + "│".join(columns) + "│"

def format_table_separator(widths, top=False, bottom=False):
    """Format table separator line."""
    if top:
        left, mid, right, cross = "┌", "─", "┐", "┬"
    elif bottom:
        left, mid, right, cross = "└", "─", "┘", "┴"
    else:
        left, mid, right, cross = "├", "─", "┤", "┼"
    
    parts = []
    for i, width in enumerate(widths):
        parts.append(mid * (width + 2))
    
    return left + cross.join(parts) + right

def format_table_header(widths, show_name=False):
    """Format the table header row."""
    if show_name:
        headers = ["Name", "Project", "Branch", "Git", "Stack", TODO_COLUMN_HEADER, ISSUE_COLUMN_HEADER, "Health"]
    else:
        headers = ["Project", "Branch", "Git", "Stack", TODO_COLUMN_HEADER, ISSUE_COLUMN_HEADER, "Health"]
    formatted_headers = [f" {header:<{width}} " for header, width in zip(headers, widths)]
    return "│" + "│".join(formatted_headers) + "│"

def format_vertical_project(project: Dict, show_name: bool = False) -> str:
    """Format a single project as a multi-line block, for terminals too
    narrow to fit even a minimum-width table."""
    lines = []

    title = project['folder']
    if show_name and project['name'] and project['name'] != project['folder']:
        title = f"{project['name']} ({project['folder']})"

    branch = project['branch'] or '-'
    # git_status is empty both for a clean repo and for "not a git repo at
    # all" (get_git_branch returns None in the latter case) -- only default
    # to the clean-repo checkmark when it's actually a git repo, otherwise
    # '✓' would falsely claim a clean, committed repo that doesn't exist.
    if project['git_status']:
        status = project['git_status']
    elif project['branch'] is not None:
        status = '✓'
    else:
        status = '-'
    lines.append(f"{title}  [{branch}] {status}")

    tech = ', '.join(project['technologies']) if project['technologies'] else '-'
    lines.append(f"  Stack:  {tech}")
    lines.append(f"  TODOs: {format_todo_text(project)}   Issues: {format_issue_text(project)}   Ideas: {format_ideas_text(project)}")
    lines.append(f"  Health: {format_health_text(project)}/100")

    if project.get('repo_url'):
        lines.append(f"  Repo:   {project['repo_url']}")

    return '\n'.join(lines)

def format_vertical_output(projects: List[Dict], show_name: bool = False) -> str:
    """Format all projects as stacked blocks instead of a table.

    Used when the terminal is too narrow to fit a table at readable column
    widths (see calculate_column_widths returning None).
    """
    blocks = [format_vertical_project(project, show_name) for project in projects]
    return '\n\n'.join(blocks)

def format_debug_info(projects):
    """Format debug information for verbose output."""
    output = []
    
    for project in projects:
        debug_data = project.get('debug') or {}

        output.append(f"\n## Debug Information for {project['name']} ({project['folder']})")

        # Health score breakdown (always available, unlike the sections
        # below which only appear when there's something to report)
        health = project.get('health_metrics')
        if health:
            output.append(f"### Health Score: {health['score']}/100")
            for signal, weight in health['signal_weights'].items():
                label = HEALTH_SIGNAL_LABELS.get(signal, signal)
                earned = health['signal_points'][signal]
                mark = '✓' if earned > 0 else '✗'
                output.append(f"  {mark} {label} ({earned}/{weight} pts)")
            if health['stagnant']:
                output.append(
                    f"  ⚠ Stagnant: open TODOs/issues with no commit in "
                    f"{config.health_stagnant_days}+ days (-{health['stagnation_penalty']} pts)"
                )

        # Technology sources
        if debug_data.get('technologies'):
            output.append("### Technology Detection Sources:")
            for tech_info in debug_data['technologies']:
                technologies_str = ', '.join(tech_info['technologies'])
                if tech_info['type'] == 'file':
                    output.append(f"  • {tech_info['source']} → {technologies_str}")
                elif tech_info['type'] == 'dependency':
                    output.append(f"  • {tech_info['source']} → {technologies_str}")
                elif tech_info['type'] == 'pattern':
                    output.append(f"  • {tech_info['source']} → {technologies_str}")
                elif tech_info['type'] == 'inference':
                    output.append(f"  • {tech_info['source']} → {technologies_str}")
        
        # TODO sources
        if debug_data.get('todos'):
            output.append("### TODO Sources:")
            for todo_info in debug_data['todos']:
                if todo_info.get('type') == 'structured':
                    items = todo_info.get('items', {})
                    metadata = todo_info.get('metadata', {})
                    output.append(f"  • {todo_info['file']} ({todo_info['lines']} lines, {items.get('total', 0)} items)")
                    if items.get('completed', 0) > 0:
                        output.append(f"    - {items['completed']} completed, {items['open']} open")
                    if metadata.get('severity_score', 0) > 0:
                        output.append(f"    - Priority score: {metadata['severity_score']}")
                elif todo_info.get('type') == 'inline':
                    inline_counts = todo_info.get('inline_counts', {})
                    counts_str = ', '.join([f"{k}: {v}" for k, v in inline_counts.items() if v > 0])
                    output.append(f"  • {todo_info['file']} (inline: {counts_str})")
                else:
                    # Legacy format
                    output.append(f"  • {todo_info['file']} ({todo_info['lines']} lines)")
        
        # Issue sources
        if debug_data.get('issues'):
            output.append("### Issue Sources:")
            for issue_info in debug_data['issues']:
                if issue_info.get('type') == 'structured':
                    items = issue_info.get('items', {})
                    metadata = issue_info.get('metadata', {})
                    output.append(f"  • {issue_info['file']} ({issue_info['lines']} lines, {items.get('total', 0)} items)")
                    if items.get('completed', 0) > 0:
                        output.append(f"    - {items['completed']} completed, {items['open']} open")
                    if metadata.get('severity_score', 0) > 0:
                        output.append(f"    - Priority score: {metadata['severity_score']}")
                    if metadata.get('labels'):
                        labels_str = ', '.join(metadata['labels'])
                        output.append(f"    - Labels: {labels_str}")
                else:
                    # Legacy format
                    output.append(f"  • {issue_info['file']} ({issue_info['lines']} lines)")
        
        # Ideas sources
        if debug_data.get('ideas'):
            output.append("### Ideas Sources:")
            for ideas_info in debug_data['ideas']:
                if ideas_info.get('type') == 'structured':
                    items = ideas_info.get('items', {})
                    metadata = ideas_info.get('metadata', {})
                    output.append(f"  • {ideas_info['file']} ({ideas_info['lines']} lines, {items.get('total', 0)} items)")
                    if items.get('completed', 0) > 0:
                        output.append(f"    - {items['completed']} completed, {items['open']} open")
                    if metadata.get('severity_score', 0) > 0:
                        output.append(f"    - Priority score: {metadata['severity_score']}")
                    if metadata.get('labels'):
                        labels_str = ', '.join(metadata['labels'])
                        output.append(f"    - Labels: {labels_str}")
                else:
                    # Legacy format
                    output.append(f"  • {ideas_info['file']} ({ideas_info['lines']} lines)")
        
        output.append("")  # Add blank line between projects

    return '\n'.join(output)

def format_csv(projects: List[Dict[str, Union[str, int, float, Path, List[str], None]]]) -> str:
    """Format projects as CSV output."""
    buffer = io.StringIO()
    writer = csv.writer(buffer)
    writer.writerow([
        'folder', 'name', 'branch', 'git_status', 'repo_url', 'technologies',
        'todo_inline', 'todo_total', 'issue_open', 'issue_total',
        'ideas_open', 'ideas_total', 'importance_score', 'health_score', 'path'
    ])

    for project in projects:
        todo_metrics = project.get('todo_metrics') or {}
        issue_metrics = project.get('issue_metrics') or {}
        ideas_metrics = project.get('ideas_metrics') or {}

        todo_inline = sum(todo_metrics.get('inline', {}).values()) if todo_metrics else 0
        todo_total = todo_metrics.get('total_items', project.get('todo_lines', 0))

        issue_items = issue_metrics.get('items', {}) if issue_metrics else {}
        issue_open = issue_items.get('open', 0)
        issue_total = issue_items.get('total', project.get('issue_lines', 0))

        ideas_items = ideas_metrics.get('items', {}) if ideas_metrics else {}
        ideas_open = ideas_items.get('open', 0)
        ideas_total = ideas_items.get('total', project.get('ideas_lines', 0))

        writer.writerow([
            project['folder'],
            project['name'],
            project['branch'] or '',
            project['git_status'] or '',
            project.get('repo_url') or '',
            '; '.join(project['technologies']) if project['technologies'] else '',
            todo_inline,
            todo_total,
            issue_open,
            issue_total,
            ideas_open,
            ideas_total,
            project['importance_score'],
            project.get('health_score', ''),
            str(project['path']),
        ])

    return buffer.getvalue()

def main():
    parser = argparse.ArgumentParser(description='Summarize projects in a directory')
    parser.add_argument('folder', nargs='?', default='.', help='Directory to scan (default: current directory)')
    parser.add_argument('-s', '--sort', choices=['alpha', 'modified', 'created', 'importance'], 
                       default='importance', help='Sort projects by alpha, modified, created date, or importance (issues, git status, TODOs)')
    output_format = parser.add_mutually_exclusive_group()
    output_format.add_argument('-j', '--json', action='store_true', help='Output results as JSON')
    output_format.add_argument('--csv', action='store_true', help='Output results as CSV')
    parser.add_argument('-V', '--verbose', action='store_true', help='Show debug information about sources of TODOs, issues, and technologies')
    parser.add_argument('--no-progress', action='store_true', help='Disable progress indicators')
    parser.add_argument('--exclude', action='append', help='Additional directories to exclude (can be used multiple times)')
    parser.add_argument('--filter', action='append', help='Additional directories to filter/ignore (can be used multiple times)')
    parser.add_argument('--show-name', action='store_true', help='Include Name column in table output')
    parser.add_argument('-v', '--version', action='version', version=f'p {VERSION}')
    
    args = parser.parse_args()
    
    # Apply command line exclusions to config
    if args.exclude:
        config.exclude_dirs.extend(args.exclude)
    
    # Apply command line filters to config
    if args.filter:
        config.filter_dirs.extend(args.filter)
    
    # Override progress setting if specified
    if args.no_progress:
        config.show_progress = False
    
    # Determine whether to show name column (command line overrides config)
    show_name = args.show_name or config.show_name_column
    
    # Resolve path
    scan_path = Path(args.folder).resolve()
    
    if not scan_path.exists():
        print(f"Error: Directory '{args.folder}' does not exist", file=sys.stderr)
        sys.exit(1)
    
    if not scan_path.is_dir():
        print(f"Error: '{args.folder}' is not a directory", file=sys.stderr)
        sys.exit(1)
    
    projects = scan_projects(scan_path, collect_debug=args.verbose)
    
    if not projects:
        if args.json:
            print(json.dumps({"projects": [], "scan_path": str(scan_path)}))
        elif args.csv:
            print(format_csv([]), end='')
        else:
            print(f"No projects found in {scan_path}")
        return
    
    # Sort projects
    if args.sort == 'alpha':
        projects.sort(key=lambda p: p['folder'].lower())
    elif args.sort == 'created':
        projects.sort(key=lambda p: p['create_time'], reverse=True)
    elif args.sort == 'modified':
        projects.sort(key=lambda p: p['mod_time'], reverse=True)
    else:  # importance (default)
        projects.sort(key=lambda p: p['importance_score'], reverse=True)
    
    # Output results
    if args.json:
        # Convert Path objects and sets to strings for JSON serialization
        def convert_sets_to_lists(obj):
            """Recursively convert sets to lists for JSON serialization."""
            if isinstance(obj, dict):
                return {k: convert_sets_to_lists(v) for k, v in obj.items()}
            elif isinstance(obj, list):
                return [convert_sets_to_lists(item) for item in obj]
            elif isinstance(obj, set):
                return list(obj)
            elif isinstance(obj, Path):
                return str(obj)
            else:
                return obj
        
        json_projects = []
        for project in projects:
            json_project = convert_sets_to_lists(project)
            json_projects.append(json_project)
        
        output = {
            "projects": json_projects,
            "scan_path": str(scan_path),
            "sort_method": args.sort,
            "total_projects": len(projects)
        }
        print(json.dumps(output, indent=2))
    elif args.csv:
        print(format_csv(projects), end='')
    else:
        print()

        # Calculate column widths (None means the terminal is too narrow
        # for a readable table even at minimum column widths)
        widths = calculate_column_widths(projects, show_name)

        if widths is None:
            print(format_vertical_output(projects, show_name))
        else:
            print(format_table_separator(widths, top=True))
            print(format_table_header(widths, show_name))
            print(format_table_separator(widths))

            for project in projects:
                print(format_table_row(project, widths, show_name))

            print(format_table_separator(widths, bottom=True))

        # Show debug information if verbose mode is enabled
        if args.verbose:
            debug_output = format_debug_info(projects)
            if debug_output.strip():
                print(debug_output)

if __name__ == '__main__':
    main()