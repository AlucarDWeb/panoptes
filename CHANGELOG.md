# Changelog

## 0.1.0 — 2026-12-30

Initial public release.

### Added

- Native Tern plugin to create, inspect, validate, and edit agent workflow skills stored in `.agents/skills/<slug>/SKILL.md`.
- Layered top-to-bottom flowchart editor with role presets (`step`, `builder`, `reviewer`, `orchestrator`, `coordinator`, `researcher`, `scout`, `auditor`), skill attachments, and SVG export.
- Deterministic graph and policy validator: checks reachability, bounded retry loops (`maxRounds` + `exhausted` or `unlimited` on `fail`), complexity-based routing (`easy`, `medium`, `hard`), and cross-provider/cross-harness self-review protection (`separateAuthors`).
- Multi-harness model picker supporting `omp`, `Pi`, and `Claude Code`, including backup models and exact effort settings.
- Automatic `<!-- panoptes:commands -->` generation on save with per-step launch commands (subagent or visible Tern tab) while preserving surrounding Markdown prose byte-for-byte.
- Built-in starting templates: Blank, Feature, Bug fix, By complexity, and Research.
- Read-only inspection of Git worktrees and local branch snapshots, plus safe staged saves with stale-file detection and symlink/traversal protection.
- Optional Carly integration using a minimized read-only graph snapshot and human-approved typed patches.
