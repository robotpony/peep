# Persistent Git Info Cache — Proposal

Status: proposed, not implemented.

## Summary

`p` re-spawns git for every scanned project on every run. This session's work already cut that from 4 subprocess calls per project to 3 (branch and status now share one `git status --porcelain --branch` call instead of two separate calls). Going further, to skip git calls entirely for repos that haven't changed since the last run, needs a cache that survives between invocations, the in-memory `_git_cache` dict is wiped the moment `p` exits.

## Problem

Subprocess spawn overhead is the dominant cost of scanning a project tree of any real size (fork/exec dwarfs the plain file I/O `p` also does for tech detection and TODO/issue/ideas scanning). Someone running `p` repeatedly, in a shell prompt hook, or just checking status a few times an hour, pays the full git cost every single time, even for repos where nothing changed since the last run a minute ago.

This has been on `TODO.md`'s backlog ("Add caching mechanism for git operations") since before this session. No profiling data exists yet showing it's slow in practice for a real project tree; see Open Questions.

## Proposal

A persistent, on-disk cache keyed by project path, with a staleness check cheap enough that checking it costs less than the git call it's avoiding.

### What gets cached, and how staleness is checked

Not all three remaining git calls are equally safe to cache across runs:

| Value | Changes when | Safe to cache persistently? |
|---|---|---|
| Branch | checkout, branch switch, commit on a new branch | Yes, `.git/HEAD`'s mtime changes on any of these |
| Remote URL | `git remote add/set-url`, rarely | Yes, `.git/config`'s mtime changes |
| Last commit time | any new commit | Yes, `.git/HEAD` (or the current branch's ref) mtime changes |
| Working-tree status (M/A/D/?) | **any file edit, staged or not** | **No** |

Working-tree status is the one value where staleness actually matters for correctness, and there's no cheap way to detect "a tracked file was edited" without running `git status` itself; nothing under `.git/` changes when you edit a file without committing (this is the exact same filesystem behavior that caused the importance-recency bug fixed earlier this session, directory/repo metadata doesn't reflect working-tree edits). So: cache branch, remote URL, and last-commit-time persistently; leave working-tree status status a fresh `git status` call every run, it's also the cheapest of the git calls to begin with since it's the one call `p` was already making regardless.

### Storage

A JSON file at `~/.cache/p/git-cache.json`, following the existing `~/.config/p/config.toml` convention for user-level state. Keyed by absolute project path; each entry stores `{branch, repo_url, last_commit_time, git_head_mtime, git_config_mtime, cached_at}`.

### Invalidation

Two layers:
1. **Mtime check**: if `.git/HEAD`'s (or `.git/config`'s, for remote URL) current mtime doesn't match what's stored, refetch and update that entry.
2. **TTL safety net**: entries older than `git_cache_ttl_seconds` (default 3600) are refetched regardless of the mtime check, in case the mtime heuristic is wrong for some workflow (see Open Questions) or there's clock skew.

A corrupt, unreadable, or schema-mismatched cache file is ignored entirely and rebuilt fresh, same "ignore config errors to maintain robustness" philosophy `p` already applies to TOML config loading.

### Configuration

```toml
git_cache_enabled = true
git_cache_ttl_seconds = 3600
git_cache_path = "~/.cache/p/git-cache.json"  # optional override
```

## Why this shape, not alternatives

- **Parallelizing git calls (threads/async)** reduces wall-clock time but not total subprocess spawns; doesn't help someone re-running `p` on a tree that mostly hasn't changed, which is the common case this is meant to speed up.
- **Caching the whole `project_data` dict** (tech detection, TODO/issue/ideas counts, health/importance scores) was considered and rejected for v1: those come from plain file reads, not subprocess spawns, so they're already cheap. Caching them adds staleness surface (a single edited file could invalidate technology detection, TODO counts, and health signals all at once) for a cost that isn't the actual bottleneck. Scoping the cache to just the three safe-to-cache git values keeps the design narrow.

## Open questions

- **Is the mtime-based staleness check reliable enough across real workflows?** Rebases, `git fetch` without merge, worktrees, and submodules all interact with `.git/` metadata differently than a plain commit/checkout. Needs testing against a handful of real repos before trusting it over the TTL alone.
- **Is this actually worth building?** No profiling exists yet showing `p` is slow in practice on a large project tree. This session's "unify branch+status into one call" change already cuts git subprocess count by 25% per project. Recommend profiling a real 50+ repo tree with timing before committing to the cache's added complexity and staleness-risk, the simpler fix might already be enough.
- **Branch/remote URL might not be worth persisting at all.** They're the cheapest of the three remaining calls (no history walk, unlike last-commit-time's `git log`) and change rarely enough that caching them saves little relative to the complexity of a second cache-invalidation path. Last-commit-time, which requires walking to the most recent commit, is the strongest candidate for caching on its own merits; branch and remote URL might be better left as always-fresh, simplifying the design to a single cached value per project.
