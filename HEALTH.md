# Project Health Scoring — Spec

Status: implemented in v1.3.0 (`calculate_health_score`, `_has_tests`, `_has_ci_config`, `_has_license`, `_has_real_readme`, `get_git_last_commit_time` in `p`).

Notes on how the open questions below were resolved for v1:
- **Monorepo/license fairness**: shipped as root-only, as scoped. A subproject inheriting a parent LICENSE scores that signal absent. Not revisited.
- **Scale**: shipped as 0-100, as the Solution section originally specified.
- **Stagnation + no git history**: not covered by the original spec text. Resolved as: the stagnation penalty only applies when there *is* commit history that's gone stale (`last_commit_time is not None`). A project with open TODOs but no git repository at all isn't penalized as "stagnant", it's just untracked, which the `remote` signal already scores separately.
- **Stagnation double-counting with importance**: shipped as specified (no special-casing). Not yet observed in practice whether this is confusing; revisit if it comes up.
- **Table visibility**: revised after initial ship, twice. First shown by combining TODOs/Issues/Ideas into one `Tasks` column to make room; then, on further feedback, reverted to `#todo` and `#issue` as separate, literally-hashtag-named columns, with Ideas dropped from the default table entirely (still available via `-V`/JSON/CSV/vertical layout). See the Output and Open Questions sections below.

## Summary

Add a `health_score` metric to `p`, separate from the existing importance score. Importance answers "what needs my attention right now"; health answers "is this project in good structural shape." The two are currently conflated: a project with zero tracked TODOs and a clean git status looks identical whether it's well-tested and CI'd, or abandoned after one commit.

## Problem

`p` only measures urgency today: open issues, uncommitted changes, TODO/FIXME density, and (as of this spec cycle) recency of modification. None of that tells you whether a project is maintainable. Two projects can sort next to each other in the table with near-identical importance scores and be in completely different states:

- Project A: no open issues, tests, CI, and a README. Quiet because it's done and solid.
- Project B: no open issues because nobody's tracking them, no tests, no CI, last commit was a proof-of-concept. Quiet because it's abandoned.

Importance scoring can't distinguish these. There's no signal in `p`'s output today for "is this project built to last."

## Solution

Add a `health_score` (0-100) computed from cheap, filesystem/git-local signals, no network calls, no dependency on external services (matches `p`'s existing design: everything it does today is local scan + local git commands).

### Signal set (v1)

| Signal | Detection | Points | Rationale |
|---|---|---|---|
| Has tests | `test/` or `tests/` dir with code files, or `pytest.ini`/`[tool:pytest]` in `setup.cfg`/`pyproject.toml`, or `*_test.*`/`test_*.*` files | 25 | Tests are the strongest single signal of an intentionally maintained codebase |
| Has CI config | `.github/workflows/*.yml`, `.gitlab-ci.yml`, `.circleci/config.yml`, `Jenkinsfile` | 20 | Automated verification on push; absence doesn't mean bad, but presence is a strong positive |
| Has a license | `LICENSE`, `LICENSE.md`, `COPYING` in root | 10 | Signals the project was set up with reuse/distribution in mind, not just a scratch directory |
| Has a real README | `README.md` exists and is more than a title line (>3 non-blank lines) | 10 | Distinguishes documented projects from placeholder stubs |
| Has a remote configured | `git config --get remote.origin.url` succeeds (already computed for the CSV `repo_url` column) | 10 | Work that only exists on one machine is one disk failure from gone |
| Commit recency | Last commit within `health_recency_days` (default 180) | up to 25, linear decay | Reuses the same decay shape as importance's recency score, longer window since "healthy" tolerates slower cadence than "important" |

Points sum, capped at 100.

### Stagnation penalty (not yet scored above)

A project with open issues/TODOs but no commits in a long time is a specific failure mode worth calling out separately, not just a low score from the table above: work was identified and then abandoned. Proposed: if `issue_metrics.items.open > 0` or the project has open TODO work (structured items not checked off, plus inline `TODO`/`FIXME`/`BUG`/`HACK` comments, which have no completion tracking so always count as open), and no commit in `health_stagnant_days` (default 365), subtract 20 points (floor 0). This is a penalty, not a missing-points case, because "actively neglected known problems" is worse than "quiet because nothing's tracked."

**Correction (post-implementation):** the first implementation used `todo_metrics.total_items > 0` as originally specified above, which counts checked-off TODO.md items too, so a project with only completed TODOs and an old commit was wrongly flagged stagnant. Fixed to use open-only counts, as this section now describes.

### Output

- New `health_score` field in JSON project objects (automatic, since JSON serializes the whole project dict).
- New `health_score` column in `--csv` output.
- **Shown in the default table** as a `Health` column (revised after initial ship: originally scoped out for table width reasons, revisited once the terminal-width-adaptation work made room). The table now shows `#todo` and `#issue` as separate columns with literal hashtag headers; Ideas doesn't get a default-table column at all. Health is also shown in the narrow-terminal stacked fallback layout.
- `-V`/`--verbose` shows a breakdown per project, following the existing pattern in `format_debug_info` (technology/TODO/issue/ideas sources): which signals hit, which didn't, and the stagnation penalty if applied.

### Configuration

New `Config` keys, following the existing pattern (see `recency_score_max`/`recency_score_days` for precedent):

```toml
health_recency_days = 180
health_stagnant_days = 365

[health_weights]
tests = 25
ci = 20
license = 10
readme = 10
remote = 10
recency = 25
stagnation_penalty = 20
```

## Success criteria

- `health_score` is computable within the existing scan budget: at most one additional `git log -1` call per project (reusing the git call caching pattern already in `_git_cache`), no new I/O beyond files `p` already walks for tech detection.
- Spot-checked against 5-10 real projects in a `p`-scanned directory, the ranking matches what the author would say by eye ("yeah, that one's healthier than that one").
- Score is available via `-j`/`--csv` without requiring `-V`; breakdown is available via `-V`.

## Scope

**In scope (v1):**
- The six signals and one penalty listed above.
- `health_score` in JSON and CSV.
- `-V` breakdown.
- TOML config overrides for weights and day thresholds.

**Out of scope (this proposal):**
- CI *passing* status (requires a GitHub/GitLab API call; `p` makes zero network calls today, don't be the first).
- Dependency vulnerability or staleness scanning (`npm audit`, `pip-audit`, etc.), different tool, different trust model.
- License compliance/compatibility checking, just presence/absence.
- Code quality or lint-based scoring, out of `p`'s stated purpose (project summarization, not code review).
- Contributor count / bus-factor, needs `git log` history parsing beyond a single `git log -1`, meaningfully more expensive on large repos.
~~Any table-column or default-view change. Health stays JSON/CSV/`-V` only until it's proven useful in practice.~~ Reversed post-ship, see Output section.

## Open questions

- **Monorepo/subproject fairness.** A subdirectory project inside a monorepo may have no root-level `LICENSE` because it inherits the parent's. Does that unfairly zero out the license signal for legitimate subprojects? Needs a decision: check parent directories up to the scan root, or accept the false negative.
- **Scale.** Is 0-100 the right range, or should health match importance's unbounded/relative scale? 0-100 reads more naturally as "percent healthy," but importance is already unbounded and additive, consistency with the existing metric has some value too.
- **Is the stagnation penalty double-counting?** Importance already scores open TODOs/issues; health's stagnation penalty triggers on the same open items combined with low recency. Worth checking in practice whether this creates confusing combinations (high importance + very low health for the same underlying reason) or whether that's exactly the intended signal ("this needs attention and isn't getting it").
- **Table visibility.** Resolved: added as a full `Health` column (a bare 0-100 number, not a compact indicator/icon). Whether a compact icon-based version would read better at a glance than the raw number is still open.
