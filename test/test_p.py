#!/usr/bin/env python3

import unittest
import tempfile
import shutil
import io
import json
import subprocess
import time
from unittest.mock import patch
from pathlib import Path
import sys
import os

# Add the parent directory to sys.path so we can import 'p'
sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

# Import functions from p (the script) using exec
import importlib.util
p_script_path = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "p")

# Read and execute the p script
with open(p_script_path, 'r') as f:
    p_code = f.read()

# Create a module object to store the functions
import types
p_module = types.ModuleType('p_module')

# Execute the code in the module's namespace
exec(p_code, p_module.__dict__)

class TestProjectScanner(unittest.TestCase):
    
    def setUp(self):
        """Set up test fixtures before each test method."""
        self.test_dir = tempfile.mkdtemp()
        self.test_path = Path(self.test_dir)
        
    def tearDown(self):
        """Clean up after each test method."""
        shutil.rmtree(self.test_dir)
    
    def test_get_git_branch(self):
        """Test git branch detection."""
        # Test non-git directory
        branch = p_module.get_git_branch(self.test_path)
        self.assertIsNone(branch)

    def test_parse_branch_from_status_line(self):
        """Test branch-name extraction from real `git status --porcelain
        --branch` '##' line formats (verified against actual git 2.55 output:
        plain branch, upstream-tracking, ahead, no-commits-yet, detached)."""
        parse = p_module._parse_branch_from_status_line
        self.assertEqual(parse("## main"), "main")
        self.assertEqual(parse("## main...origin/main"), "main")
        self.assertEqual(parse("## main...origin/main [ahead 1]"), "main")
        self.assertEqual(parse("## main...origin/main [ahead 1, behind 2]"), "main")
        self.assertEqual(parse("## No commits yet on main"), "main")
        self.assertIsNone(parse("## HEAD (no branch)"))

    def test_get_git_branch_and_status_matches_individual_wrappers(self):
        """Test that get_git_branch()/get_git_status() return the same
        values as the combined get_git_branch_and_status() they now wrap."""
        (self.test_path / "README.md").write_text("# Repo")
        self._git_commit_all(self.test_path)

        combined_branch, combined_status = p_module.get_git_branch_and_status(self.test_path)
        self.assertEqual(p_module.get_git_branch(self.test_path), combined_branch)
        self.assertEqual(p_module.get_git_status(self.test_path), combined_status)
        self.assertEqual(combined_status, '✓')  # clean, just committed

    def test_get_git_branch_and_status_detached_head_uses_default_branch(self):
        """Test that a detached HEAD falls back to config.default_git_branch,
        matching the old git-branch-only call's empty-output fallback."""
        (self.test_path / "README.md").write_text("# Repo")
        self._git_commit_all(self.test_path)
        subprocess.run(['git', 'checkout', '-q', '--detach', 'HEAD'], cwd=self.test_path, check=True)

        branch, _ = p_module.get_git_branch_and_status(self.test_path)
        self.assertEqual(branch, p_module.config.default_git_branch)

    def test_get_git_branch_and_get_git_status_share_one_subprocess_call(self):
        """Regression test: calling get_git_branch() then get_git_status() on
        the same (uncached) path must spawn one git process, not two."""
        (self.test_path / "README.md").write_text("# Repo")
        self._git_commit_all(self.test_path)

        real_run = subprocess.run
        with patch('subprocess.run', wraps=real_run) as mock_run:
            p_module.get_git_branch(self.test_path)
            p_module.get_git_status(self.test_path)
            self.assertEqual(mock_run.call_count, 1)

    def test_get_git_remote_url_no_remote(self):
        """Test remote URL lookup on a directory with no git remote."""
        url = p_module.get_git_remote_url(self.test_path)
        self.assertIsNone(url)

    def test_normalize_repo_url_https(self):
        """Test that plain https remotes are passed through with .git stripped."""
        self.assertEqual(
            p_module.normalize_repo_url("https://github.com/user/repo.git"),
            "https://github.com/user/repo"
        )

    def test_normalize_repo_url_scp_syntax(self):
        """Test that scp-like git@host:owner/repo remotes convert to browsable URLs."""
        self.assertEqual(
            p_module.normalize_repo_url("git@github.com:user/repo.git"),
            "https://github.com/user/repo"
        )

    def test_normalize_repo_url_ssh_scheme(self):
        """Test that ssh://git@host/owner/repo remotes convert to browsable URLs."""
        self.assertEqual(
            p_module.normalize_repo_url("ssh://git@github.com/user/repo.git"),
            "https://github.com/user/repo"
        )

    def test_normalize_repo_url_drops_credentials(self):
        """Test that users, passwords, tokens and queries never survive."""
        for url in (
            "https://me:not-real@github.com/user/repo.git",
            "https://not-real@github.com/user/repo.git",
            "https://me:not-real@x@github.com/user/repo.git",
            "http://me:not-real@github.com/user/repo.git",
            "https://github.com/user/repo.git?token=not-real",
            "ssh://me:not-real@github.com/user/repo.git",
        ):
            with self.subTest(url=url):
                self.assertRegex(p_module.normalize_repo_url(url), r"^https?://github\.com/user/repo$")

    def test_no_output_prints_remote_credentials(self):
        """Test JSON, CSV, the vertical layout and the preview with a token
        in the remote, and that it still matches a clone without one."""
        first = self.test_path / "first"
        second = self.test_path / "second"
        self._make_repo_with_remote(first, "https://me:not-real@github.com/acme/widgets.git")
        self._make_repo_with_remote(second, "git@github.com:acme/widgets.git")
        projects = [p_module.get_project_info(path, scan_root=self.test_path) for path in (first, second)]
        p_module.mark_duplicate_projects(projects)
        self.assertTrue(projects[0]['is_duplicate'])

        outputs = {
            'json': json.dumps(projects, default=str),
            'csv': p_module.format_csv(projects),
            'vertical': p_module.format_vertical_output(projects),
            'preview': p_module.generate_preview_html(projects, self.test_path),
        }
        for name, output in outputs.items():
            with self.subTest(output=name):
                self.assertIn('github.com/acme/widgets', output)
                self.assertNotIn('not-real', output)

    def test_calculate_recency_score_recent(self):
        """Test that a just-modified project gets the max recency score."""
        import time
        score = p_module.calculate_recency_score(time.time())
        self.assertEqual(score, p_module.config.recency_score_max)

    def test_calculate_recency_score_stale(self):
        """Test that a project untouched beyond the decay window scores 0."""
        import time
        stale_time = time.time() - (p_module.config.recency_score_days + 1) * 86400
        score = p_module.calculate_recency_score(stale_time)
        self.assertEqual(score, 0)

    def test_calculate_recency_score_none(self):
        """Test that a missing mod_time scores 0 rather than raising."""
        self.assertEqual(p_module.calculate_recency_score(None), 0)

    def test_importance_score_recency_without_tracked_items(self):
        """Test that a recently modified project with no TODOs/issues/ideas still
        gets a non-zero importance score, driven by recency alone."""
        (self.test_path / "README.md").write_text("# Untracked Project")
        project = p_module.get_project_info(self.test_path, scan_root=self.test_path)
        self.assertGreater(project['importance_score'], 0)

    def test_extract_project_name_from_readme(self):
        """Test extracting project name from README.md."""
        readme_path = self.test_path / "README.md"
        readme_path.write_text("# Test Project\n\nThis is a test project.")
        
        name = p_module.extract_project_name(readme_path)
        self.assertEqual(name, "Test Project")
    
    def test_extract_project_name_no_readme(self):
        """Test extracting project name when README.md doesn't exist."""
        readme_path = self.test_path / "README.md"
        
        name = p_module.extract_project_name(readme_path)
        self.assertIsNone(name)
    
    def test_detect_technologies_python(self):
        """Test technology detection for Python projects."""
        (self.test_path / "requirements.txt").write_text("flask==2.0.0")
        
        technologies = p_module.detect_technologies(self.test_path)
        self.assertIn("Python", technologies)
    
    def test_detect_python_by_py_files(self):
        """Test Python detection by .py files."""
        (self.test_path / "main.py").write_text("print('hello world')")
        
        technologies = p_module.detect_technologies(self.test_path)
        self.assertIn("Python", technologies)
    
    def test_detect_python_by_test_files(self):
        """Test Python detection by test directory .py files."""
        test_dir = self.test_path / "test"
        test_dir.mkdir()
        (test_dir / "test_main.py").write_text("import unittest")
        
        technologies = p_module.detect_technologies(self.test_path)
        self.assertIn("Python", technologies)
    
    def test_detect_python_by_shebang(self):
        """Test Python detection by shebang in executable."""
        script_path = self.test_path / "script"
        script_path.write_text("#!/usr/bin/env python3\nprint('hello')")
        script_path.chmod(0o755)  # Make executable
        
        technologies = p_module.detect_technologies(self.test_path)
        self.assertIn("Python", technologies)
    
    def test_detect_technologies_javascript(self):
        """Test technology detection for JavaScript projects."""
        (self.test_path / "package.json").write_text('{"name": "test", "dependencies": {"react": "^18.0.0"}}')
        
        technologies = p_module.detect_technologies(self.test_path)
        self.assertIn("JS", technologies)
        self.assertIn("node.js", technologies)
        self.assertIn("react", technologies)
    
    def test_detect_technologies_docker(self):
        """Test technology detection for Docker projects."""
        (self.test_path / "Dockerfile").write_text("FROM node:18")
        
        technologies = p_module.detect_technologies(self.test_path)
        self.assertIn("Docker", technologies)
    
    def test_is_project_directory_with_readme(self):
        """Test project detection with README.md."""
        (self.test_path / "README.md").write_text("# Test Project")
        
        is_project = p_module.is_project_directory(self.test_path)
        self.assertTrue(is_project)
    
    def test_is_project_directory_with_package_json(self):
        """Test project detection with package.json."""
        (self.test_path / "package.json").write_text('{"name": "test"}')
        
        is_project = p_module.is_project_directory(self.test_path)
        self.assertTrue(is_project)
    
    def test_is_project_directory_empty(self):
        """Test project detection with empty directory."""
        is_project = p_module.is_project_directory(self.test_path)
        self.assertFalse(is_project)
    
    def test_count_todo_lines(self):
        """Test counting TODO lines."""
        (self.test_path / "TODO.md").write_text("# TODOs\n\n- Task 1\n- Task 2\n")
        
        todo_count = p_module.count_todo_lines(self.test_path)
        self.assertEqual(todo_count, 5)  # Updated to match actual line count including empty lines
    
    def test_count_structured_items(self):
        """Test counting structured items in markdown with enhanced completion detection."""
        content = """# TODO List
        
- [ ] Task 1
- [x] Task 2 (checkbox completed)
- Task 3 basic
- ~Task 4 strikethrough~
- Task 5 *completed*
- ✓ Task 6 with checkmark
- Task 7 (done)
  - Nested task (should be ignored)
    - Double nested (should be ignored)
1. Numbered task 1 (should be ignored)
2. Numbered task 2 (should be ignored)

Some text and headers should be ignored.

- Final task
"""
        items = p_module.count_structured_items(content)
        self.assertEqual(items['total'], 8)  # Only top-level bullet points, no numbered lists
        self.assertEqual(items['completed'], 5)  # [x], ~strikethrough~, *completed*, ✓, (done)  
        self.assertEqual(items['open'], 3)  # [ ], basic, final task
    
    def test_count_structured_items_completion_patterns(self):
        """Test various completion patterns in structured items."""
        content = """
- [x] Standard checkbox completed
- [X] Uppercase checkbox completed  
- [ ] Empty checkbox (open)
- ~Strikethrough item~
- Task with ~partial strikethrough~ text
- Item *completed*
- Item **done**
- Item *finished*
- ✓ Checkmark at start
- ✅ Green checkmark at start
- ☑️ Ballot box checkmark at start
- Regular item (completed)
- Another item (done)
- Final item (finished)
- Open item without completion markers
- Item with *incomplete* text (should be open)
- Item with (incomplete) status (should be open)
"""
        items = p_module.count_structured_items(content)
        self.assertEqual(items['total'], 17)
        # Completed items: [x], [X], ~strikethrough~, ~partial~, *completed*, **done**, *finished*,
        # ✓, ✅, ☑️, (completed), (done), (finished)
        self.assertEqual(items['completed'], 13)
        self.assertEqual(items['open'], 4)  # [ ], open item, *incomplete*, (incomplete)
    
    def test_count_structured_items_indentation_levels(self):
        """Test that only top-level items are counted, ignoring nested items."""
        content = """
- Top level item 1
  - Nested item 1.1 (should be ignored)
    - Double nested 1.1.1 (should be ignored)
  - Nested item 1.2 (should be ignored)
- Top level item 2
    - Indented item 2.1 (should be ignored)
- Top level item 3
  * Different bullet nested (should be ignored)
  + Plus bullet nested (should be ignored)

  - Item with leading blank (should be ignored)
- Final top level item
"""
        items = p_module.count_structured_items(content)
        self.assertEqual(items['total'], 4)  # Only the 4 top-level items
        self.assertEqual(items['completed'], 0)  # None are marked as completed
        self.assertEqual(items['open'], 4)
    
    def test_count_structured_items_numbered_lists_ignored(self):
        """Test that numbered lists are completely ignored."""
        content = """
- Bullet item 1
- Bullet item 2 [x]
1. Numbered item 1 (should be ignored)
2. Numbered item 2 [x] (should be ignored)
3. Numbered item 3 *completed* (should be ignored)
- Bullet item 3
10. Double digit numbered (should be ignored)
- Final bullet item
"""
        items = p_module.count_structured_items(content)
        self.assertEqual(items['total'], 4)  # Only bullet items
        self.assertEqual(items['completed'], 1)  # Only bullet item 2 [x]
        self.assertEqual(items['open'], 3)
    
    def test_count_structured_items_edge_cases(self):
        """Test edge cases and malformed content."""
        content = """
- Valid item
-Invalid item without space (should be ignored)
- Item with multiple [x] [x] checkboxes (should count as completed)
- Item with mixed ~strikethrough~ and [x] patterns (should count as completed)  
- Item ending with period *completed*.
- 
- Empty item content after bullet
-   Item with spaces but no content after dash (should be ignored)

# Headers should be ignored
## Even with - dashes in them

Regular text with - dashes should be ignored
Text ending with dash -

- Last valid item
"""
        items = p_module.count_structured_items(content)
        self.assertEqual(items['total'], 8)  # All bullet items with spaces after dash
        self.assertEqual(items['completed'], 3)  # Multiple [x], ~strikethrough~ and [x], *completed*.
        self.assertEqual(items['open'], 5)  # Valid item, empty item, empty content, spaces item, last valid item
    
    def test_extract_issue_metadata(self):
        """Test extracting metadata from issue content."""
        content = """# Bug Report
        
This is a high priority issue that needs urgent attention.
        
<!-- labels: bug, ui, frontend -->
        
- [ ] Fix the important bug
- [ ] Test the fix
        
Medium priority task here.
Low priority enhancement.
"""
        metadata = p_module.extract_issue_metadata(content)
        self.assertEqual(metadata['priority_counts']['high'], 1)  # from "high priority" phrase (urgent not matching separately)
        self.assertEqual(metadata['priority_counts']['medium'], 1) 
        self.assertEqual(metadata['priority_counts']['low'], 1)
        self.assertIn('bug', metadata['labels'])
        self.assertIn('ui', metadata['labels'])
        self.assertIn('frontend', metadata['labels'])
        self.assertGreater(metadata['severity_score'], 0)
    
    def test_scan_inline_todos(self):
        """Test scanning inline TODOs in code files."""
        # Create Python file with inline TODOs
        (self.test_path / "code.py").write_text("""
# TODO: Implement this function
def placeholder():
    # FIXME: This is broken
    # BUG: Memory leak here
    pass
""")
        
        # Create JavaScript file with inline TODOs
        (self.test_path / "script.js").write_text("""
// TODO: Add error handling
function test() {
    // FIXME: Optimize this
    return null;
}
""")
        
        counts = p_module.scan_inline_todos(self.test_path)
        self.assertEqual(counts['todo'], 2)  # One in each file
        self.assertEqual(counts['fixme'], 2)  # One in each file
        self.assertEqual(counts['bug'], 1)   # Only in Python file
    
    def test_count_todo_items_enhanced(self):
        """Test enhanced TODO counting with both structured and inline."""
        # Create structured TODO file
        (self.test_path / "TODO.md").write_text("""# Project TODOs
        
- [ ] Task 1 (high priority)
- [x] Task 2 (completed)
- Task 3
""")
        
        # Create code file with inline TODOs
        (self.test_path / "main.py").write_text("""
# TODO: Refactor this
def main():
    # FIXME: Handle errors
    pass
""")
        
        metrics = p_module.count_todo_items(self.test_path)
        self.assertEqual(metrics['structured']['items']['total'], 3)
        self.assertEqual(metrics['structured']['items']['completed'], 1)
        self.assertEqual(metrics['inline']['todo'], 1)
        self.assertEqual(metrics['inline']['fixme'], 1)
        self.assertEqual(metrics['total_items'], 5)  # 3 structured + 2 inline
    
    def test_count_issue_items_enhanced(self):
        """Test enhanced issue counting with priority detection."""
        (self.test_path / "ISSUES.md").write_text("""# Issues
        
<!-- labels: bug, frontend -->
        
- [ ] Critical bug in login system (urgent)
- [ ] Medium priority UI improvement  
- [x] Low priority style fix (completed)
""")
        
        metrics = p_module.count_issue_items(self.test_path)
        self.assertEqual(metrics['items']['total'], 3)
        self.assertEqual(metrics['items']['completed'], 1)
        self.assertEqual(metrics['items']['open'], 2)
        self.assertEqual(metrics['priority_counts']['high'], 1)  # urgent
        self.assertEqual(metrics['priority_counts']['medium'], 1)
        self.assertEqual(metrics['priority_counts']['low'], 1)
        self.assertIn('bug', metrics['labels'])
        self.assertIn('frontend', metrics['labels'])
    
    def test_scan_projects(self):
        """Test scanning projects."""
        # Create a project directory
        project_dir = self.test_path / "test-project"
        project_dir.mkdir()
        (project_dir / "README.md").write_text("# Test Project")
        
        projects = p_module.scan_projects(self.test_path)
        self.assertEqual(len(projects), 1)
        self.assertEqual(projects[0]['folder'], 'test-project')
    
    def test_config_loading(self):
        """Test configuration loading."""
        # Test that config object exists and has expected attributes
        self.assertTrue(hasattr(p_module.config, 'max_project_name_length'))
        self.assertTrue(hasattr(p_module.config, 'git_timeout'))
        self.assertTrue(hasattr(p_module.config, 'exclude_dirs'))
    
    def test_depth_limiting(self):
        """Test depth limiting in directory scanning."""
        # Create nested directories
        deep_dir = self.test_path / "level1" / "level2" / "level3"
        deep_dir.mkdir(parents=True)
        (deep_dir / "README.md").write_text("# Deep Project")
        
        # Scan with default depth (should find it)
        projects = p_module.scan_projects(self.test_path)
        self.assertTrue(any(p['name'] == 'Deep Project' for p in projects))
        
        # Test with limited depth by temporarily changing config
        original_depth = p_module.config.max_scan_depth
        p_module.config.max_scan_depth = 1
        try:
            projects_limited = p_module.scan_projects(self.test_path)
            # Should not find the deep project with limited depth
            self.assertFalse(any(p['name'] == 'Deep Project' for p in projects_limited))
        finally:
            # Restore original depth
            p_module.config.max_scan_depth = original_depth
    
    def test_custom_technology_detection(self):
        """Test custom technology detection."""
        # Add custom tech file to config
        original_custom = p_module.config.custom_tech_files.copy()
        p_module.config.custom_tech_files['test.config'] = ['CustomTech']
        
        try:
            (self.test_path / "test.config").write_text("custom config")
            technologies = p_module.detect_technologies(self.test_path)
            self.assertIn("CustomTech", technologies)
        finally:
            # Restore original config
            p_module.config.custom_tech_files = original_custom
    
    def test_filtering(self):
        """Test directory filtering."""
        # Create directories that should be excluded
        excluded_dir = self.test_path / "__pycache__"
        excluded_dir.mkdir()
        (excluded_dir / "README.md").write_text("# Should be excluded")
        
        # Create a normal project
        normal_dir = self.test_path / "normal-project"
        normal_dir.mkdir()
        (normal_dir / "README.md").write_text("# Normal Project")
        
        projects = p_module.scan_projects(self.test_path)
        project_names = [p['name'] for p in projects]
        
        self.assertIn("Normal Project", project_names)
        self.assertNotIn("Should be excluded", project_names)
    
    def test_na_technology_detection_readme_only(self):
        """Test n/a technology detection for README-only projects."""
        (self.test_path / "README.md").write_text("# New Project\n\nComing soon...")
        
        technologies = p_module.detect_technologies(self.test_path)
        self.assertIn("n/a", technologies)
    
    def test_na_technology_detection_git_only(self):
        """Test n/a technology detection for git repos without code."""
        git_dir = self.test_path / ".git"
        git_dir.mkdir()
        (git_dir / "config").write_text("[core]\n    repositoryformatversion = 0")
        
        technologies = p_module.detect_technologies(self.test_path)
        self.assertIn("n/a", technologies)
    
    def test_na_technology_detection_planning_files(self):
        """Test n/a technology detection for projects with planning files."""
        (self.test_path / "TODO.md").write_text("# TODO\n\n- Plan the project\n- Write code")
        (self.test_path / "DESIGN.md").write_text("# Design\n\nArchitecture notes...")
        
        technologies = p_module.detect_technologies(self.test_path)
        self.assertIn("n/a", technologies)
    
    def test_no_na_when_code_exists(self):
        """Test that n/a is not added when actual code exists."""
        (self.test_path / "README.md").write_text("# Project")
        (self.test_path / "main.py").write_text("print('hello')")
        
        technologies = p_module.detect_technologies(self.test_path)
        self.assertNotIn("n/a", technologies)
        self.assertIn("Python", technologies)
    
    def test_ignore_image_files_in_issue_tracking(self):
        """Test that image files are ignored when scanning for issue files."""
        # Create an image file with "bug" in the name
        bug_image = self.test_path / "bug_screenshot.png"
        bug_image.write_bytes(b'\x89PNG\r\n\x1a\n\x00\x00\x00\rIHDR\x00\x00\x00\x01\x00\x00\x00\x01')  # Minimal PNG header
        
        # Create a legitimate issue file
        issues_file = self.test_path / "ISSUES.md"
        issues_file.write_text("# Issues\n\n- Bug 1\n- Bug 2\n")
        
        # Count issue lines - should only count the markdown file, not the image
        issue_count = p_module.count_issue_lines(self.test_path)
        self.assertEqual(issue_count, 5)  # Only from ISSUES.md, not the image (updated count)
    
    def test_ignore_various_image_extensions(self):
        """Test that various image file extensions are ignored."""
        # Create image files with issue-related names but different extensions
        image_files = [
            "bug_report.jpg", "issue_diagram.png", "problem_screenshot.gif",
            "error_image.bmp", "bug_flow.svg", "issue_chart.webp",
            "bug_screenshot.avif", "issue_photo.jfif", "BUG_chart.eps",
            "issue_video.webm", "bug_clip.mp4", "issue_movie.avi",
            "bug_presentation.pdf", "issue_animation.apng"
        ]
        
        for image_file in image_files:
            image_path = self.test_path / image_file
            image_path.write_bytes(b'\xff\xd8\xff\xe0')  # Minimal binary header
        
        # Create a real issues file
        (self.test_path / "ISSUES.txt").write_text("Real issue content\nLine 2\n")
        
        # Should only count lines from the text file, not any images
        issue_count = p_module.count_issue_lines(self.test_path)
        self.assertEqual(issue_count, 3)  # Only from ISSUES.txt (updated count)
    
    def test_count_issue_lines_with_debug(self):
        """Test counting issue lines with debug information."""
        # Create both text and image files
        (self.test_path / "BUG_REPORT.md").write_text("# Bug Report\n\nDetails here\n")
        (self.test_path / "bug_screenshot.png").write_bytes(b'\x89PNG\r\n\x1a\n')
        
        debug_info = []
        issue_count = p_module.count_issue_lines(self.test_path, debug_info)
        
        # Should count 4 lines from markdown file (including empty line from newline)
        self.assertEqual(issue_count, 4)
        
        # Debug info should only mention the markdown file, not the image
        self.assertEqual(len(debug_info), 1)
        self.assertEqual(debug_info[0]['file'], 'BUG_REPORT.md')
        self.assertEqual(debug_info[0]['lines'], 4)
    
    def test_cwd_folder_name_display(self):
        """Test that CWD folder name shows actual directory name instead of '.'."""
        # Create a project in the test directory
        (self.test_path / "README.md").write_text("# Test Project")
        
        # Get project info with scan_root same as project_path (simulating CWD scan)
        project_info = p_module.get_project_info(self.test_path, scan_root=self.test_path)
        
        # Should show actual directory name, not "."
        self.assertEqual(project_info['folder'], self.test_path.name)
        self.assertNotEqual(project_info['folder'], ".")
    
    def test_cwd_folder_name_nested_projects(self):
        """Test that nested projects still show correct relative paths."""
        # Create nested project structure
        nested_dir = self.test_path / "nested" / "project"
        nested_dir.mkdir(parents=True)
        (nested_dir / "README.md").write_text("# Nested Project")
        
        # Get project info with scan_root as parent (simulating scanning from parent)
        project_info = p_module.get_project_info(nested_dir, scan_root=self.test_path)
        
        # Should show the relative path from scan root
        self.assertEqual(project_info['folder'], "nested/project")
        self.assertNotEqual(project_info['folder'], ".")

    def test_format_csv_header_and_row(self):
        """Test CSV output includes a header and one row per project."""
        (self.test_path / "README.md").write_text("# CSV Project")
        (self.test_path / "TODO.md").write_text("- open item\n- [x] done item\n")

        project = p_module.get_project_info(self.test_path, scan_root=self.test_path)
        csv_output = p_module.format_csv([project])

        rows = list(p_module.csv.reader(io.StringIO(csv_output)))
        self.assertEqual(rows[0][:7], ['folder', 'name', 'branch', 'git_status', 'repo_url', 'duplicate_of', 'technologies'])
        self.assertEqual(len(rows), 2)
        self.assertEqual(rows[1][0], self.test_path.name)

    def test_format_csv_empty_projects(self):
        """Test CSV output with no projects still returns a header row."""
        csv_output = p_module.format_csv([])
        rows = list(p_module.csv.reader(io.StringIO(csv_output)))
        self.assertEqual(len(rows), 1)
        self.assertEqual(rows[0][0], 'folder')

    def test_format_debug_info_ideas_only(self):
        """Test that verbose debug output isn't skipped when only Ideas debug info exists."""
        ideas_dir = self.test_path / "ideas"
        ideas_dir.mkdir()
        (ideas_dir / "IDEAS.md").write_text("- A neat idea\n")
        (self.test_path / "README.md").write_text("# Ideas Only Project")

        project = p_module.get_project_info(self.test_path, collect_debug=True, scan_root=self.test_path)

        # Force technologies/todos/issues debug to be empty so only 'ideas' has data,
        # isolating the bug where format_debug_info ignored the 'ideas' key.
        project['debug']['technologies'] = []
        project['debug']['todos'] = []
        project['debug']['issues'] = []

        debug_output = p_module.format_debug_info([project])
        self.assertIn("Ideas Sources:", debug_output)
        self.assertIn("IDEAS.md", debug_output)

    def _build_wide_project(self):
        """Build a project with a long tech stack and several tracked items,
        the kind of content that used to make the table overflow narrow
        terminals."""
        (self.test_path / "README.md").write_text("# Space Command")
        (self.test_path / "package.json").write_text(
            '{"dependencies": {"react": "1.0.0", "vue": "1.0.0", "typescript": "1.0.0"}}'
        )
        (self.test_path / "TODO.md").write_text("\n".join(f"- item {i}" for i in range(20)))
        (self.test_path / "ISSUES.md").write_text("- open issue\n- [x] closed issue\n")
        return p_module.get_project_info(self.test_path, scan_root=self.test_path)

    def test_calculate_column_widths_never_overflows_terminal(self):
        """Regression test: rendered table width must never exceed the
        terminal width it was sized for, at any width down to the point
        where the layout switches to the vertical fallback."""
        project = self._build_wide_project()
        original_columns = os.environ.get('COLUMNS')
        try:
            for terminal_width in [200, 120, 100, 90, 80, 75]:
                os.environ['COLUMNS'] = str(terminal_width)
                widths = p_module.calculate_column_widths([project], show_name=False)
                self.assertIsNotNone(widths, f"expected a table to fit at {terminal_width} columns")
                rendered_width = sum(widths) + len(widths) * 3 + 1
                self.assertLessEqual(
                    rendered_width, terminal_width,
                    f"table rendered at {rendered_width} chars, wider than the {terminal_width}-column terminal"
                )
        finally:
            if original_columns is None:
                os.environ.pop('COLUMNS', None)
            else:
                os.environ['COLUMNS'] = original_columns

    def test_calculate_column_widths_falls_back_below_minimum(self):
        """Test that a terminal too narrow for even minimum-width columns
        returns None instead of an overflowing table."""
        project = self._build_wide_project()
        original_columns = os.environ.get('COLUMNS')
        try:
            os.environ['COLUMNS'] = '30'
            widths = p_module.calculate_column_widths([project], show_name=False)
            self.assertIsNone(widths)
        finally:
            if original_columns is None:
                os.environ.pop('COLUMNS', None)
            else:
                os.environ['COLUMNS'] = original_columns

    def test_format_vertical_output(self):
        """Test the narrow-terminal fallback layout includes key project info."""
        project = self._build_wide_project()
        output = p_module.format_vertical_output([project], show_name=False)
        self.assertIn(self.test_path.name, output)
        self.assertIn("Stack:", output)
        self.assertIn("TODOs:", output)
        self.assertIn("Health:", output)

    def test_format_health_text(self):
        """Test the Health column renders the health score, or '-' if absent."""
        project = self._build_wide_project()
        self.assertEqual(p_module.format_health_text(project), str(project['health_metrics']['score']))
        self.assertEqual(p_module.format_health_text({}), '-')

    def test_table_header_has_hashtag_todo_issue_and_health_columns(self):
        """Test the default table header uses '#todo'/'#issue'/'Health' as
        separate columns, with no Ideas column and no old TODOs/Issues labels."""
        project = self._build_wide_project()
        widths = p_module.calculate_column_widths([project], show_name=False)
        header = p_module.format_table_header(widths, show_name=False)
        self.assertIn("#todo", header)
        self.assertIn("#issue", header)
        self.assertIn("Health", header)
        self.assertNotIn("TODOs", header)
        self.assertNotIn("Issues", header)
        self.assertNotIn("#ideas", header)

    def test_table_row_has_no_ideas_value(self):
        """Test that the default table row doesn't leak the Ideas count,
        Ideas stays out of the compact table by design."""
        project = self._build_wide_project()
        widths = p_module.calculate_column_widths([project], show_name=False)
        row = p_module.format_table_row(project, widths, show_name=False)
        ideas_text = p_module.format_ideas_text(project)
        # Only a meaningful check if the Ideas value wouldn't coincidentally
        # collide with a TODO/Issue/Health value already in the row.
        if ideas_text not in (p_module.format_todo_text(project), p_module.format_issue_text(project), p_module.format_health_text(project)):
            self.assertNotIn(f" {ideas_text} ", row)

    def test_format_metric_text_helpers_match_table_row(self):
        """Test that the shared metric formatters produce what format_table_row expects."""
        project = self._build_wide_project()
        self.assertEqual(p_module.format_todo_text(project), f"0/{project['todo_metrics']['total_items']}")
        self.assertEqual(p_module.format_issue_text(project), "1/2")

    def _git_commit_all(self, path, message="commit", commit_date=None):
        """Init a git repo (if needed) and commit everything currently in
        path, optionally backdated via commit_date (e.g. '@1610000000 +0000')
        for testing recency/stagnation logic."""
        env = os.environ.copy()
        env['GIT_AUTHOR_NAME'] = 'Test'
        env['GIT_AUTHOR_EMAIL'] = 'test@example.com'
        env['GIT_COMMITTER_NAME'] = 'Test'
        env['GIT_COMMITTER_EMAIL'] = 'test@example.com'
        if commit_date:
            env['GIT_AUTHOR_DATE'] = commit_date
            env['GIT_COMMITTER_DATE'] = commit_date

        subprocess.run(['git', 'init'], cwd=path, capture_output=True, env=env, check=True)
        subprocess.run(['git', 'add', '-A'], cwd=path, capture_output=True, env=env, check=True)
        subprocess.run(['git', 'commit', '-m', message], cwd=path, capture_output=True, env=env, check=True)

    def test_has_tests_via_test_directory(self):
        """Test detection via a tests/ directory with code files."""
        tests_dir = self.test_path / "tests"
        tests_dir.mkdir()
        (tests_dir / "test_main.py").write_text("def test_x(): pass")
        self.assertTrue(p_module._has_tests(self.test_path))

    def test_has_tests_via_pytest_ini(self):
        """Test detection via a pytest.ini marker with no tests/ directory."""
        (self.test_path / "pytest.ini").write_text("[pytest]\n")
        self.assertTrue(p_module._has_tests(self.test_path))

    def test_has_tests_false_when_absent(self):
        """Test that a project with no test signal returns False."""
        (self.test_path / "main.py").write_text("print('hi')")
        self.assertFalse(p_module._has_tests(self.test_path))

    def test_has_ci_config_github_actions(self):
        """Test CI detection via .github/workflows/*.yml."""
        workflows_dir = self.test_path / ".github" / "workflows"
        workflows_dir.mkdir(parents=True)
        (workflows_dir / "ci.yml").write_text("name: CI\n")
        self.assertTrue(p_module._has_ci_config(self.test_path))

    def test_has_ci_config_false_when_absent(self):
        """Test that a project with no CI config returns False."""
        self.assertFalse(p_module._has_ci_config(self.test_path))

    def test_has_license(self):
        """Test license detection in the project root."""
        self.assertFalse(p_module._has_license(self.test_path))
        (self.test_path / "LICENSE").write_text("MIT")
        self.assertTrue(p_module._has_license(self.test_path))

    def test_has_real_readme_stub_vs_real(self):
        """Test that a title-only README doesn't count, but a real one does."""
        readme_path = self.test_path / "README.md"
        readme_path.write_text("# Just a Title")
        self.assertFalse(p_module._has_real_readme(self.test_path))

        readme_path.write_text("# Real Project\n\nThis does something.\n\nAnd more here.\n\nOne more line.\n")
        self.assertTrue(p_module._has_real_readme(self.test_path))

    def test_get_git_last_commit_time_no_git(self):
        """Test that a non-git directory returns None, not an error."""
        self.assertIsNone(p_module.get_git_last_commit_time(self.test_path))

    def test_get_git_last_commit_time_with_commit(self):
        """Test that a real commit's timestamp comes back close to now."""
        (self.test_path / "README.md").write_text("# Repo")
        self._git_commit_all(self.test_path)
        last_commit_time = p_module.get_git_last_commit_time(self.test_path)
        self.assertIsNotNone(last_commit_time)
        self.assertLess(abs(time.time() - last_commit_time), 60)

    def test_calculate_health_score_all_signals_present(self):
        """Test a fully-healthy project scores at (or near) the max."""
        (self.test_path / "README.md").write_text("# Healthy Project\n\nDetails.\n\nMore details.\n\nEven more.\n")
        (self.test_path / "LICENSE").write_text("MIT")
        tests_dir = self.test_path / "tests"
        tests_dir.mkdir()
        (tests_dir / "test_main.py").write_text("def test_x(): pass")
        workflows_dir = self.test_path / ".github" / "workflows"
        workflows_dir.mkdir(parents=True)
        (workflows_dir / "ci.yml").write_text("name: CI\n")
        self._git_commit_all(self.test_path)

        project = p_module.get_project_info(self.test_path, scan_root=self.test_path)
        # No real remote configured (git init doesn't add one), so remote
        # signal is the one expected gap.
        self.assertEqual(project['health_metrics']['signal_hits']['tests'], True)
        self.assertEqual(project['health_metrics']['signal_hits']['ci'], True)
        self.assertEqual(project['health_metrics']['signal_hits']['license'], True)
        self.assertEqual(project['health_metrics']['signal_hits']['readme'], True)
        self.assertEqual(project['health_metrics']['signal_hits']['remote'], False)
        self.assertGreaterEqual(project['health_score'], 90)
        self.assertEqual(project['health_score'], project['health_metrics']['score'])

    def test_calculate_health_score_no_signals(self):
        """Test a project with no health signals scores 0."""
        (self.test_path / "main.py").write_text("print('hi')")
        project = p_module.get_project_info(self.test_path, scan_root=self.test_path)
        self.assertEqual(project['health_score'], 0)

    def test_calculate_health_score_stagnation_penalty(self):
        """Test that open tracked work plus an old commit triggers the
        stagnation penalty, not just a lower recency score."""
        (self.test_path / "TODO.md").write_text("- unresolved item\n")
        old_date = "@" + str(int(time.time()) - (p_module.config.health_stagnant_days + 10) * 86400) + " +0000"
        self._git_commit_all(self.test_path, commit_date=old_date)

        project = p_module.get_project_info(self.test_path, scan_root=self.test_path)
        self.assertTrue(project['health_metrics']['stagnant'])
        self.assertGreater(project['health_metrics']['stagnation_penalty'], 0)

    def test_calculate_health_score_no_penalty_without_open_work(self):
        """Test that an old, quiet-but-clean project isn't penalized for
        stagnation just because it hasn't been touched recently."""
        (self.test_path / "README.md").write_text("# Quiet Project\n\nDone.\n\nNothing pending.\n")
        old_date = "@" + str(int(time.time()) - (p_module.config.health_stagnant_days + 10) * 86400) + " +0000"
        self._git_commit_all(self.test_path, commit_date=old_date)

        project = p_module.get_project_info(self.test_path, scan_root=self.test_path)
        self.assertFalse(project['health_metrics']['stagnant'])
        self.assertEqual(project['health_metrics']['stagnation_penalty'], 0)

    def test_calculate_health_score_no_penalty_for_completed_todos_only(self):
        """Regression test: a TODO.md with only checked-off items must not
        count as 'open work' for the stagnation penalty, even with an old
        commit. Previously used total_items (open + completed + inline),
        which wrongly flagged finished-but-quiet projects as stagnant."""
        (self.test_path / "TODO.md").write_text("- [x] already done\n- [x] also done\n")
        old_date = "@" + str(int(time.time()) - (p_module.config.health_stagnant_days + 10) * 86400) + " +0000"
        self._git_commit_all(self.test_path, commit_date=old_date)

        project = p_module.get_project_info(self.test_path, scan_root=self.test_path)
        # Sanity: total_items is non-zero (the old, buggy check would trigger here)
        self.assertGreater(project['todo_metrics']['total_items'], 0)
        self.assertFalse(project['health_metrics']['stagnant'])
        self.assertEqual(project['health_metrics']['stagnation_penalty'], 0)

    def test_importance_recency_prefers_commit_time_over_directory_mtime(self):
        """Regression test: importance's recency score must track the last
        commit, not the project directory's own mtime. Editing a tracked
        file doesn't update a directory's mtime on most filesystems (only
        adding/removing/renaming a direct child does), so two freshly
        created temp directories both have a 'now' mtime regardless of how
        old their last commit is -- only last_commit_time distinguishes them."""
        recent_project_path = self.test_path / "recent"
        recent_project_path.mkdir()
        (recent_project_path / "README.md").write_text("# Recent")
        self._git_commit_all(recent_project_path)

        old_project_path = self.test_path / "old"
        old_project_path.mkdir()
        (old_project_path / "README.md").write_text("# Old")
        old_date = "@" + str(int(time.time()) - (p_module.config.recency_score_days + 10) * 86400) + " +0000"
        self._git_commit_all(old_project_path, commit_date=old_date)

        recent_project = p_module.get_project_info(recent_project_path, scan_root=self.test_path)
        old_project = p_module.get_project_info(old_project_path, scan_root=self.test_path)

        self.assertGreater(recent_project['importance_score'], old_project['importance_score'])

    def test_format_vertical_project_non_git_does_not_claim_clean_repo(self):
        """Regression test: a non-git project must not render as '✓' (clean
        repo) in the narrow-terminal layout. git_status is empty both for a
        clean repo and for 'not a git repo at all'; only branch being None
        distinguishes them."""
        (self.test_path / "main.py").write_text("print('hi')")
        project = p_module.get_project_info(self.test_path, scan_root=self.test_path)
        self.assertIsNone(project['branch'])

        block = p_module.format_vertical_project(project, show_name=False)
        self.assertNotIn('✓', block)

    def _make_repo_with_remote(self, path, remote_url, message="commit"):
        path.mkdir(parents=True, exist_ok=True)
        (path / "README.md").write_text(f"# {path.name}")
        self._git_commit_all(path, message=message)
        subprocess.run(['git', 'remote', 'add', 'origin', remote_url], cwd=path, check=True)

    def test_mark_duplicate_projects_flags_shared_remote(self):
        """Two projects with the same origin remote are both flagged, and
        each points at the other's path."""
        first = self.test_path / "first"
        second = self.test_path / "second"
        self._make_repo_with_remote(first, "git@github.com:acme/widgets.git")
        self._make_repo_with_remote(second, "https://github.com/acme/widgets.git")

        projects = [
            p_module.get_project_info(first, scan_root=self.test_path),
            p_module.get_project_info(second, scan_root=self.test_path),
        ]
        p_module.mark_duplicate_projects(projects)

        self.assertTrue(projects[0]['is_duplicate'])
        self.assertTrue(projects[1]['is_duplicate'])
        self.assertEqual(projects[0]['duplicate_paths'], [str(second)])
        self.assertEqual(projects[1]['duplicate_paths'], [str(first)])

    def test_mark_duplicate_projects_ignores_unique_remotes(self):
        """A project whose remote isn't shared with anything else in the
        scan isn't flagged."""
        first = self.test_path / "first"
        second = self.test_path / "second"
        self._make_repo_with_remote(first, "git@github.com:acme/widgets.git")
        self._make_repo_with_remote(second, "git@github.com:acme/gadgets.git")

        projects = [
            p_module.get_project_info(first, scan_root=self.test_path),
            p_module.get_project_info(second, scan_root=self.test_path),
        ]
        p_module.mark_duplicate_projects(projects)

        self.assertFalse(projects[0]['is_duplicate'])
        self.assertFalse(projects[1]['is_duplicate'])
        self.assertEqual(projects[0]['duplicate_paths'], [])

    def test_mark_duplicate_projects_ignores_no_remote(self):
        """Projects with no git remote at all (or no git repo) are never
        flagged, even against each other."""
        first = self.test_path / "first"
        first.mkdir()
        (first / "main.py").write_text("print('hi')")

        projects = [p_module.get_project_info(first, scan_root=self.test_path)]
        p_module.mark_duplicate_projects(projects)

        self.assertFalse(projects[0]['is_duplicate'])

    def test_is_linked_worktree_true_for_worktree(self):
        """A directory created by `git worktree add` is detected as a linked
        worktree, not a standalone clone."""
        main_repo = self.test_path / "main-repo"
        self._make_repo_with_remote(main_repo, "git@github.com:acme/widgets.git")

        worktree_path = self.test_path / "main-repo-wt"
        subprocess.run(
            ['git', 'worktree', 'add', '-b', 'wt-branch', str(worktree_path)],
            cwd=main_repo, capture_output=True, check=True,
        )

        self.assertTrue(p_module.is_linked_worktree(worktree_path))
        self.assertFalse(p_module.is_linked_worktree(main_repo))

    def test_mark_duplicate_projects_excludes_linked_worktrees(self):
        """A linked worktree sharing its main repo's remote isn't flagged as
        a duplicate clone; multiple worktrees off one remote is intentional."""
        main_repo = self.test_path / "main-repo"
        self._make_repo_with_remote(main_repo, "git@github.com:acme/widgets.git")

        worktree_path = self.test_path / "main-repo-wt"
        subprocess.run(
            ['git', 'worktree', 'add', '-b', 'wt-branch', str(worktree_path)],
            cwd=main_repo, capture_output=True, check=True,
        )

        projects = [
            p_module.get_project_info(main_repo, scan_root=self.test_path),
            p_module.get_project_info(worktree_path, scan_root=self.test_path),
        ]
        p_module.mark_duplicate_projects(projects)

        self.assertFalse(projects[0]['is_duplicate'])
        self.assertFalse(projects[1]['is_duplicate'])

    def test_format_git_status_text_prefixes_duplicate_marker(self):
        """The Git column text gets DUPLICATE_MARKER prepended, not
        appended, so it survives the column's leftmost-preserving
        truncation."""
        clean_dup = {'git_status': '', 'is_duplicate': True}
        dirty_dup = {'git_status': 'M', 'is_duplicate': True}
        not_dup = {'git_status': 'M', 'is_duplicate': False}

        self.assertEqual(p_module.format_git_status_text(clean_dup), p_module.DUPLICATE_MARKER)
        self.assertEqual(p_module.format_git_status_text(dirty_dup), p_module.DUPLICATE_MARKER + 'M')
        self.assertEqual(p_module.format_git_status_text(not_dup), 'M')

    def test_format_vertical_project_shows_duplicate_marker_and_paths(self):
        """The stacked layout shows the duplicate marker on the status line
        and a 'Dup of' line listing the other path(s)."""
        first = self.test_path / "first"
        second = self.test_path / "second"
        self._make_repo_with_remote(first, "git@github.com:acme/widgets.git")
        self._make_repo_with_remote(second, "git@github.com:acme/widgets.git")

        projects = [
            p_module.get_project_info(first, scan_root=self.test_path),
            p_module.get_project_info(second, scan_root=self.test_path),
        ]
        p_module.mark_duplicate_projects(projects)

        block = p_module.format_vertical_project(projects[0], show_name=False)
        self.assertIn(p_module.DUPLICATE_MARKER, block)
        self.assertIn(f"Dup of: {second}", block)

    def test_format_csv_includes_duplicate_of_column(self):
        """CSV rows list the other duplicate's path in duplicate_of, blank
        when the project isn't a duplicate."""
        first = self.test_path / "first"
        second = self.test_path / "second"
        self._make_repo_with_remote(first, "git@github.com:acme/widgets.git")
        self._make_repo_with_remote(second, "git@github.com:acme/widgets.git")

        projects = [
            p_module.get_project_info(first, scan_root=self.test_path),
            p_module.get_project_info(second, scan_root=self.test_path),
        ]
        p_module.mark_duplicate_projects(projects)

        csv_output = p_module.format_csv(projects)
        rows = list(p_module.csv.reader(io.StringIO(csv_output)))
        header = rows[0]
        dup_col = header.index('duplicate_of')
        self.assertEqual(rows[1][dup_col], str(second))
        self.assertEqual(rows[2][dup_col], str(first))

    # --- Report mode (--report) ---

    def _git(self, path, *args):
        """Run git in a temporary repo, failing the test on error."""
        env = dict(os.environ, GIT_AUTHOR_NAME='Test', GIT_AUTHOR_EMAIL='test@example.com',
                   GIT_COMMITTER_NAME='Test', GIT_COMMITTER_EMAIL='test@example.com')
        result = subprocess.run(['git', *args], cwd=path, capture_output=True, text=True, env=env)
        self.assertEqual(result.returncode, 0, result.stderr)
        return result.stdout

    def _make_pushed_repo(self, name="work"):
        """Create a repo with one commit on main, pushed to a local bare repo."""
        remote = self.test_path / "remotes" / f"{name}.git"
        remote.mkdir(parents=True)
        self._git(remote, 'init', '-q', '--bare', '-b', 'main')
        repo = self.test_path / "projects" / name
        repo.mkdir(parents=True)
        self._git(repo, 'init', '-q', '-b', 'main')
        self._commit_file(repo, 'README.md', f"# {name}\n", 'First commit')
        self._git(repo, 'remote', 'add', 'origin', str(remote))
        self._git(repo, 'push', '-q', '-u', 'origin', 'main')
        return repo

    def _commit_file(self, repo, name, text, message):
        (repo / name).write_text(text)
        self._git(repo, 'add', name)
        self._git(repo, 'commit', '-q', '-m', message)

    def _run_report(self, *args):
        """Run p as a command on the projects folder and return its output."""
        result = subprocess.run([sys.executable, p_script_path, '--report', *args, str(self.test_path / "projects")],
                                cwd=self.test_dir, capture_output=True, text=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        return result.stdout

    def test_report_git_clean_pushed_repo_is_quiet(self):
        """A clean, pushed repo with nothing open collapses to one line, and
        .DS_Store doesn't count as a change."""
        repo = self._make_pushed_repo()
        (repo / ".DS_Store").write_text("noise")
        git = p_module.collect_git_report(repo)
        self.assertEqual((git['state'], git['branch'], git['upstream']), ('ok', 'main', 'origin/main'))
        self.assertEqual((git['ahead'], git['behind'], git['changed_files']), (0, 0, 0))
        self.assertEqual(git['last_commit']['subject'], 'First commit')

        output = self._run_report()
        self.assertIn('1 project, 1 quiet', output)
        self.assertIn('- work: main, last commit', output)
        self.assertNotIn('## work', output)

    def test_report_git_changed_files_by_kind(self):
        """Files are listed as staged, modified or untracked; renames and
        names with spaces parse, and a file can be both staged and modified."""
        repo = self._make_pushed_repo()
        self._commit_file(repo, 'old name.txt', 'some text\n' * 5, 'Second')
        self._git(repo, 'mv', 'old name.txt', 'new name.txt')
        (repo / 'README.md').write_text('# staged\n')
        self._git(repo, 'add', 'README.md')
        (repo / 'README.md').write_text('# and modified\n')
        (repo / 'notes.txt').write_text('x')
        git = p_module.collect_git_report(repo)
        self.assertEqual(sorted(git['staged']), ['README.md', 'new name.txt'])
        self.assertEqual(git['modified'], ['README.md'])
        self.assertEqual(git['untracked'], ['notes.txt'])
        self.assertEqual(git['changed_files'], 3)
        self.assertEqual(git['ahead'], 1)

    def test_report_git_merge_conflict(self):
        """An unfinished merge is named, with its conflicted file."""
        repo = self._make_pushed_repo()
        self._git(repo, 'checkout', '-q', '-b', 'other')
        self._commit_file(repo, 'README.md', 'theirs\n', 'Theirs')
        self._git(repo, 'checkout', '-q', 'main')
        self._commit_file(repo, 'README.md', 'ours\n', 'Ours')
        subprocess.run(['git', 'merge', 'other'], cwd=repo, capture_output=True)
        git = p_module.collect_git_report(repo)
        self.assertEqual(git['operation'], 'merge')
        self.assertEqual(git['conflicted'], ['README.md'])
        self.assertIn('Unfinished merge', self._run_report())

    def test_report_git_no_remote_stash_and_local_branches(self):
        """Stashes, branches on no remote, and a missing remote are reported."""
        repo = self._make_pushed_repo()
        self._git(repo, 'checkout', '-q', '-b', 'idea')
        self._commit_file(repo, 'a.txt', 'a', 'A')
        self._commit_file(repo, 'b.txt', 'b', 'B')
        self._git(repo, 'checkout', '-q', 'main')
        (repo / 'README.md').write_text('changed')
        self._git(repo, 'stash', 'push', '-q', '-m', 'half done')
        git = p_module.collect_git_report(repo)
        self.assertEqual(git['unpushed_branches'], [{'name': 'idea', 'commits': 2, 'remote_differs': False}])
        self.assertEqual(len(git['stashes']), 1)
        self.assertIn('half done', git['stashes'][0]['message'])
        self.assertTrue(git['has_remote'])

        self._git(repo, 'remote', 'remove', 'origin')
        self.assertFalse(p_module.collect_git_report(repo)['has_remote'])
        self.assertIn('**No remote**', self._run_report())

    def test_report_git_ahead_and_behind(self):
        """Ahead and behind come from the last fetch, whose date is given."""
        repo = self._make_pushed_repo()
        self._commit_file(repo, 'a.txt', 'a', 'Pushed, then dropped here')
        self._git(repo, 'push', '-q')
        self._git(repo, 'reset', '-q', '--hard', 'HEAD~1')
        self._commit_file(repo, 'b.txt', 'b', 'Only here')
        self.assertIsNone(p_module.collect_git_report(repo)['last_fetch'])
        self._git(repo, 'fetch', '-q')
        git = p_module.collect_git_report(repo)
        self.assertEqual((git['ahead'], git['behind']), (1, 1))
        self.assertIsNotNone(git['last_fetch'])

    def test_report_git_failure_is_not_clean(self):
        """A git error is reported as unknown, never as clean or quiet."""
        repo = self._make_pushed_repo()
        with patch.dict(p_module.__dict__, {'_report_git': lambda *args: None}):
            git = p_module.collect_git_report(repo)
        self.assertEqual(git, {'state': 'error'})
        self.assertEqual(p_module.collect_git_report(self.test_path), {'state': 'none'})
        self.assertFalse(p_module.is_quiet_report({'git': git}))

    def test_report_folds_worktrees_into_their_repo(self):
        """Linked worktrees, hidden or beside the repo, are listed under it
        and their plan files aren't read twice."""
        repo = self._make_pushed_repo()
        self._commit_file(repo, 'PLAN.md', '- [ ] Only once\n', 'Plan')
        self._git(repo, 'worktree', 'add', '-q', '-b', 'one', str(repo / '.claude' / 'worktrees' / 'one'))
        self._git(repo, 'worktree', 'add', '-q', '-b', 'two', str(repo.parent / 'work-two'))
        output = json.loads(self._run_report('-j'))
        self.assertEqual([p['folder'] for p in output['projects']], ['work'])
        report = output['projects'][0]['report']
        self.assertEqual(sorted(tree['branch'] for tree in report['git']['worktrees']), ['one', 'two'])
        self.assertEqual(report['plan']['open_items'], 1)

    def test_report_submodule_is_not_a_project(self):
        """A submodule is covered by its parent, whose documents don't
        include the submodule's."""
        module = self._make_pushed_repo('module')
        self._commit_file(module, 'PLAN.md', '- [ ] Belongs to the module\n', 'Plan')
        parent = self._make_pushed_repo('parent')
        self._git(parent, '-c', 'protocol.file.allow=always', 'submodule', '--quiet', 'add', str(module), 'theme')
        self.assertTrue(p_module.is_submodule(parent / 'theme'))
        projects = [{'path': parent}, {'path': parent / 'theme'}, {'path': module}]
        self.assertEqual(p_module.filter_report_projects(projects), [{'path': parent}, {'path': module}])
        self.assertEqual(p_module.collect_documents_report(parent)['plan']['files'], [])

    def test_report_clean_clone_points_to_the_first(self):
        """A second clean clone at the same commit doesn't repeat the items."""
        repo = self._make_pushed_repo()
        self._commit_file(repo, 'PLAN.md', '- [ ] Only once\n', 'Plan')
        self._git(repo, 'push', '-q')
        self._git(repo.parent, 'clone', '-q', str(self.test_path / 'remotes' / 'work.git'), 'again')
        projects = json.loads(self._run_report('-j', '-s', 'alpha'))['projects']
        self.assertEqual([p['report']['plan']['open_items'] for p in projects], [1, 0])
        self.assertTrue(projects[1]['report']['same_as'].endswith('/again'))

    def test_report_does_not_write_to_projects(self):
        """The report leaves every file alone, the git index included, even
        when `git status` would like to refresh it."""
        repo = self._make_pushed_repo()
        os.utime(repo / 'README.md', (1, 1))  # makes the index's cached stat stale

        def snapshot():
            return {str(f): (f.stat().st_mtime_ns, f.read_bytes()) for f in self.test_path.rglob('*') if f.is_file()}

        before = snapshot()
        self._run_report()
        self._run_report('-j')
        self.assertEqual(snapshot(), before)

    def test_parse_plan_sections_and_counts(self):
        """Open boxes are grouped by heading, first open section first; code
        blocks, comments, and ticked or struck items don't count."""
        sections = p_module.parse_plan("""# Plan
## Phase 1
- [x] Done
## Phase 2
### Parts
- [ ] First
  - [ ] Nested
1. [ ] Numbered
- [ ] ~~Dropped~~
- Plain note
```
- [ ] In code
```
<!--
- [ ] In a comment
-->
## Phase 3
- [ ] Later
""", '2026-12-24')
        self.assertEqual([(s['heading'], s['open']) for s in sections], [('Phase 2 \u203a Parts', 3), ('Phase 3', 1)])
        self.assertEqual(sections[0]['items'][0], {'line': 6, 'text': 'First', 'snooze': None, 'due': False})
        self.assertEqual(sections[1]['items'][0]['line'], 18)

    def test_parse_plan_open_heading_takes_plain_bullets(self):
        """Plain bullets under '## Open' are open; those under Fixed aren't,
        and both sides of a conflict count once."""
        sections = p_module.parse_plan("""# Bugs
## Open #todo
<<<<<<< HEAD
- [ ] **Crash** on start
=======
- **Crash** on start
>>>>>>> other
- Second bug
  - its detail
- ~~Gone~~
- None yet
## Fixed
- Old bug
""", '2026-12-24')
        self.assertEqual([i['text'] for i in sections[0]['items']], ['Crash on start', 'Second bug'])
        self.assertEqual(len(sections), 1)

    def test_parse_plan_snooze(self):
        """Snoozes are due once their date comes, a heading's covers its
        items, and a date that isn't real is ignored."""
        sections = p_module.parse_plan("""## Now
- [ ] Past #snooze/2026-12-01
- [ ] Today #snooze/2026-12-24
- [ ] Future #snooze/2027-01-01
- [ ] Not a date #snooze/2026-13-45
- [x] Done #snooze/2026-12-01
## Held #snooze/2027-02-01
- [ ] Covered
- [ ] Its own #snooze/2026-12-02
""", '2026-12-24')
        self.assertEqual([(s['open'], s['due'], s['snoozed']) for s in sections], [(4, 2, 1), (2, 1, 1)])
        self.assertEqual(sections[0]['items'][0]['text'], 'Past')

    def test_parse_waiting_blank_answers(self):
        """Blank Answer lines are found with their question; filled ones, on
        the line or below it, aren't."""
        answers, sections = p_module.parse_waiting("""## Questions
1. **Colour**: which one? Recommended: blue.
   Answer:
2. Size?
   Answer: Large. (Bruce, 2026-12-01)
3. Shape?
   Answer:
   Round, I think.
4. A long one?

   With more detail.

   **Answer:**

5. Not answered at all?
```
Answer:
```
""")
        self.assertEqual([(a['line'], a['question']) for a in answers],
                         [(3, '1. Colour: which one? Recommended: blue.'), (13, '4. A long one?')])
        self.assertEqual([i['text'] for i in sections[0]['items']], ['Not answered at all?'])

    def test_parse_waiting_answered_wording(self):
        """Struck, answered, decided and settled items are left out; words
        that only sound like it aren't mistaken for an answer."""
        _, sections = p_module.parse_waiting("""## Open questions
1. ~~Which verbs?~~ Settled by Ana.
2. **Clocks**: settled with Ana, 2026-11-25.
3. Answered 2026-11-16: yes.
4. Which database? *Decided* (Ana): SQLite.
5. Does it fit? Decided last, once the format settles.
6. The look, to be decided.
7. None.
### Answered
- Old question?
### For the site
- New question?
""")
        self.assertEqual([(s['heading'], s['open']) for s in sections], [('Open questions', 2), ('For the site', 1)])
        self.assertEqual([i['line'] for i in sections[0]['items']], [6, 7])

    def test_parse_waiting_heading_choice(self):
        """Only headings meant for the owner count, 'Questions' needs items
        that ask something, and a plan's Open list is left to parse_plan()."""
        parse = p_module.parse_waiting
        self.assertEqual(len(parse("## Questions for Ana\n- Which one?\n", 'Ana')[1]), 1)
        self.assertEqual(parse("## Questions for John\n- Which one?\n", 'Ana')[1], [])
        self.assertEqual(parse("## Questions\n- Q1. A session MUST post them.\n")[1], [])
        self.assertEqual(parse("### Open In\n- A setting\n")[1], [])
        self.assertEqual(len(parse("## Open\n- A thing\n")[1]), 1)
        self.assertEqual(parse("## Open\n- A thing\n", plan_file=True)[1], [])
        self.assertEqual(parse("## Questions\nQuestions 1 to 2: all as recommended.\n\n1. This?\n2. That?\n")[1], [])

    def test_report_writing_in_progress(self):
        """Drafts by front matter or folder are listed; templates, output and
        published posts aren't."""
        files = {
            'content/yaml.md': '---\ntitle: "A post"\ndraft: true # for now\n---\nThree words here\n',
            'content/toml.md': '+++\ndraft = true\n+++\nTwo words\n',
            'content/live.md': '---\ndraft: false\n---\nText\n',
            'content/about-drafts.md': 'Set `draft: true`:\n\n---\ndraft: true\n---\n',
            'docs/story/world.md': 'Once upon a time\n',
            'docs/story/README.md': 'About this folder\n',
            'archetypes/default.md': '---\ndraft: true\n---\n',
            'public/drafts/copy.md': 'Output\n',
            'tests/fixtures/drafts/sample.md': 'Fixture\n',
        }
        for name, text in files.items():
            path = self.test_path / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(text)
        writing = {w['file']: w for w in p_module.collect_documents_report(self.test_path)['writing']}
        self.assertEqual(sorted(writing), ['content/toml.md', 'content/yaml.md', 'docs/story/world.md'])
        self.assertEqual((writing['content/yaml.md']['title'], writing['content/yaml.md']['words']), ('A post', 3))

    def test_report_caps_say_what_was_left_out(self):
        """Lists are cut to report_max_items and the rest is counted."""
        repo = self._make_pushed_repo()
        items = ''.join(f'- [ ] Item {n} ' + 'x' * 500 + '\n' for n in range(30))
        (repo / 'TODO.md').write_text('## Next\n' + items)
        output = self._run_report()
        self.assertIn('`TODO.md`: 30 open', output)
        self.assertIn('- and 25 more', output)
        self.assertNotIn('x' * 200, output)
        plan = p_module.collect_documents_report(repo)['plan']
        self.assertEqual(plan['files'][0]['sections'][0]['open'], 30)
        self.assertEqual(len(plan['files'][0]['sections'][0]['items']), p_module.REPORT_JSON_ITEMS)

    def test_report_notes_plans_it_cannot_count(self):
        """A plan with no checkboxes is named, not passed off as finished."""
        repo = self._make_pushed_repo()
        self._commit_file(repo, 'PLAN.md', '## Next\n- Build the thing\n', 'Plan')
        self._git(repo, 'push', '-q')
        self.assertIn('not counted, no checkboxes: `PLAN.md`', self._run_report())

    def test_report_keeps_secrets_out(self):
        """Remote credentials and tokens are stripped, and files named for
        secrets aren't read, not even through a symlink."""
        self.assertEqual(p_module.clean_remote_url('https://me:not-real@example.com/a/b?token=x'),
                         'https://example.com/a/b')
        self.assertEqual(p_module.redact_text('key ghp_' + 'a' * 36), 'key [redacted]')
        repo = self._make_pushed_repo()
        (repo / 'secrets-todo.md').write_text('- [ ] not-real\n')
        (repo / '.env').write_text('- [ ] not-real\n')
        (repo / 'TODO.md').symlink_to(repo / '.env')
        self._git(repo, 'remote', 'set-url', 'origin', 'https://me:not-real@example.com/a/b.git')
        self.assertNotIn('not-real', self._run_report())
        self.assertNotIn('not-real', self._run_report('-j'))

    def test_report_only_changes_output_when_asked(self):
        """Without --report, the JSON has no report data, and --report is
        refused with --csv."""
        self._make_pushed_repo()
        folder = str(self.test_path / 'projects')
        plain = subprocess.run([sys.executable, p_script_path, '-j', folder], capture_output=True, text=True)
        self.assertNotIn('report', json.loads(plain.stdout)['projects'][0])
        refused = subprocess.run([sys.executable, p_script_path, '--report', '--csv', folder],
                                 capture_output=True, text=True)
        self.assertEqual(refused.returncode, 2)

if __name__ == '__main__':
    unittest.main()