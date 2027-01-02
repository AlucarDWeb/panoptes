# Changelog

## 0.1.2 — 2027-01-02

### Added

- **Pull request after a save** — After each save, Panoptes asks whether to create a pull request on GitHub with only the saved workflow. It leaves the branch, index and other files of the checkout as they are, updates the pull request that is already open, and never undoes changes made on GitHub. Needs an `origin` on github.com and the GitHub CLI.

## 0.1.1 — 2026-12-30

### Added

- **Shared validator and simulator semantics** — Unified routing, complexity escalation, retry limits, backup handling, and cross-provider model identity across static validation and simulation, with explicit incomplete-visit reporting and minimal BFS counterexamples.
- **Interactive graph simulator** — New `Simulate` view on drafts, saved workflows, and read-only Git snapshots with step-by-step execution, back/reset, hypothetical complexity and backup branches, repetition pause, counterexample replay, and stale-draft invalidation.
- **Global v3 policies** — Opt-in schema version `3` (v2 workflows stay untouched) adding `maxReviewRounds` with `reviewExhaustedTo`, typed terminal exits (`approved`, `open`, `blocked`), approval-after-last-write enforcement, optional `separateFamilies`, and Carly policy guards.
- **Isolated parallel branch groups** — Parallel `groups` on v3 with isolated `output` and `writeScope` paths, serialized `exclusive` resources, shared review-round budgets, deterministic single-delivery explicit `join`, and incomplete-branch routing.
- **Five new workflow templates** — Arena, Adversarial Review, Research Council, Continuous Improvement, and Audit templates on v3 with no preset commercial models.
- **Experiment definition and bundle export** — New `Experiments` view to define controlled v1 experiments (blocking undeclared variable changes) and export separated local bundles (`manifest.json`, `candidate-package.json`, `reserved-checks.json`, `evaluator-key.json`, and optional anonymized `judge-package.json`).
- **Read-only result import and local comparison** — Import external harness result JSON files (bounded 2 MiB, symlink-safe, read-only) to compare variants with coverage counts, median/IQR metrics, separated active vs wait time, reversed-order pairwise ties, follow-up window checks, and no automatic promotion.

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
