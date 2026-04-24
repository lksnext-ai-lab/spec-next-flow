# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [3.1.0] — 2026-04-25

### Changed

- Rework the Bash bootstrap wizard screen backend for VS Code Git Bash, separating visible terminal UI from captured stdout values.
- Fix repeated header redraws across the interactive wizard by removing redundant pre-renders for step and choice screens.
- Improve prompt, menu, changelog, and confirmation rendering so the bootstrap flow advances reliably through multiline and numeric-input fallbacks.

## [3.0.0] — 2026-03-31

### Changed

- Automate the Release Please workflow on pushes to `main` so merged release PRs materialize as GitHub releases and version tags.
- Standardize release tags as `vX.Y.Z` in the release configuration.
- Harden bootstrap update mode with semantic version comparison to avoid false positives and accidental downgrades.
- Document `VERSION` as the canonical source of truth for bootstrap update checks.

## [2.5.5] — 2026-03-06

### Fixed

- Fix self-update: replace bulk `Remove-Item -Recurse` + `Copy-Item -Recurse` with per-file copy, avoiding lock errors on Windows when updating `tools/` while the script is running.
- Add per-file live output during update (prefixed `upd`/`new`).
- Add per-file error trapping; errors accumulate and are listed in the update summary, which turns yellow when any copy fails.

## [2.5.4] — 2026-03-06

### Fixed

- Fix update dirty-file warning: exclude untracked (`??`) files from managed-path check so only tracked modified/deleted files are shown as needing attention before update.

## [2.5.3] — 2026-03-06

### Fixed

- Fix update mode: replace `git sparse-checkout set` with `git sparse-checkout disable` in `Get-UpdateSource` (PS) and `get_update_source` (bash) to correctly expand cone-mode sparse clones and update all managed paths, not just root-level files.

## [2.5.2] — 2026-03-06

### Changed

- Fix update flow menu re-render: anchor menu row before loop to prevent sub-content (changelog, file list) from pushing menu down on each iteration.

## [2.5.1] — 2026-03-06

### Changed

- Add direct-edit and temp-file-cleanup policies to all agents, spec.instructions, and copilot-instructions.

## [2.5.0] — 2026-03-06

### Changed

- Fix `irm | iex` one-liner compatibility: wrap script body in `& { } @args` scriptblock.
- Fix `$PSCommandPath` empty in iex mode: `Find-RunMode` falls back to cwd.
- Move PSScriptAnalyzer suppressions to `tools/PSScriptAnalyzerSettings.psd1`.

## [2.4.2] — 2026-03-06

### Changed

- Version bumped to 2.4.2.

## [2.4.0] — 2026-03-05

### Changed

- Version bumped to 2.4.0 manually (release-please workflow replaced with manual trigger)
- GitHub Actions release workflow changed to `workflow_dispatch` only; no longer runs automatically on push to `main`

## [2.3.0](https://github.com/lksnext-ai-lab/spec-kit-template/compare/v2.2.1...v2.3.0) — 2025-07-08

### Added

- **Auto-update system**: bootstrap detects existing SPEC-KIT installations via `tools/.speckit` and offers interactive update flow
- **Interactive selector**: arrow-key navigation with contextual hint panels for all multi-choice prompts (replaces numbered input)
- **`--check` flag**: exits 0 (up to date) or 1 (update available) for CI integration
- **`--update` flag**: forces re-application of managed files even when versions match
- **`.speckit` control file**: JSON metadata (version, install date, managed paths) generated at install time
- **Update menu**: view changelog, view affected files, apply update, or skip
- **Git dirty-tree protection**: detects uncommitted changes in managed files with double-confirmation before overwriting
- **VS Code reload prompt**: offers automatic workspace reload after update
- **LKS Next branding**: header and footer display "by LKS Next" attribution

### Changed

- Version bumped to 2.3.0 with `# x-release-please-version` marker for automated releases
- Header updated with "by LKS Next" line in both PS1 and SH scripts
- Summary box updated with "SPEC KIT by LKS Next" footer branding

## [2.2.1](https://github.com/lksnext-ai-lab/spec-kit-template/releases/tag/v2.2.1)

### Fixed

- Initial public release with bootstrap wizard for Windows (PowerShell) and Unix (Bash)
