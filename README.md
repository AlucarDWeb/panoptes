# Panoptes

A native [Tern](https://stencil.so) plugin for editing and validating agent workflow skills stored in Git repositories.

Panoptes reads and writes `.agents/skills/<slug>/SKILL.md` files containing a versioned `panoptes-workflow` block. Workflows stay plain Markdown in your repository—reviewable in pull requests and usable by coding agents without Panoptes open.

Panoptes configures and validates workflows. It does not execute agents or hold runtime state, and it never commits to your branch.

## Features

- **Visual flowchart editor** — Layered top-to-bottom graph with parallel branches, bounded retry loops, keyboard navigation, and SVG export.
- **Policy & graph validation** — Blocks saving invalid graphs: duplicate IDs, unreachable steps, ambiguous routes, unbounded loops, and self-review paths.
- **Self-review protection** — Tracks code authorship across every execution path (including retry escalations and backup models) and prevents a model from reviewing code it authored, across providers, harnesses, and dated model variants.
- **Complexity-based routing** — Route steps by work complexity (`easy`, `medium`, `hard`). Builders can declare a minimum complexity so escalated work automatically routes to the matching reviewer.
- **Multi-harness models** — Pick models, efforts, and backup models across `omp`, `Pi`, and `Claude Code`.
- **Generated step commands** — On every save, updates a fenced `<!-- panoptes:commands -->` section with exact launch commands (subagent when the runner uses the same harness, visible Tern tab otherwise) while leaving surrounding prose byte-identical.
- **Templates & role presets** — Start from Blank, Feature, Bug fix, By complexity, or Research, with 8 role presets (`step`, `builder`, `reviewer`, `orchestrator`, `coordinator`, `researcher`, `scout`, `auditor`) and up to 8 skill references per step.
- **Git worktrees & branch snapshots** — Switch between local worktrees or inspect other local branches read-only.
- **Safe saves** — Previews a unified diff before writing, stages changes through Tern's document API, checks file revisions against external edits, and refuses symlink escapes or path traversal.
- **Pull request after a save** — Once a workflow is saved, Panoptes asks whether to create a pull request on GitHub. It contains only that workflow file: your branch, index, and other changes stay as they are. While it is open, later saves update it.
- **Optional Carly assistance** — Ask Carly to propose typed graph patches from a minimized read-only snapshot (no titles, instructions, paths, or repo files are shared). Proposals are validated and require explicit human approval.

## Requirements

- **OS:** Linux (tested on Linux x64; macOS is not yet verified)
- **Tern:** Local Tern session (tested with Tern 1.0.7)
- **Tools:** `python3` and `git` on `PATH`
- **Optional pull requests:** an `origin` on github.com, and the [GitHub CLI](https://cli.github.com) signed in with `gh auth login`
- **Optional harnesses:** `omp`, `pi`, and/or `claude` for live model catalog discovery

## Installation

Install directly from GitHub:

```bash
tern plugin install github.com/AlucarDWeb/panoptes
```

To update an existing installation:

```bash
tern plugin install github.com/AlucarDWeb/panoptes --force
```

For local development from a cloned checkout:

```bash
tern plugin link /path/to/panoptes
```

Open Panoptes from Tern's command palette with **Open Panoptes**.

## Pull requests

After a save, **Create pull request** pushes the saved file to the branch `panoptes/<slug>` and opens a pull request against the default branch. **Not now** sends nothing.

The saved change also stays in your folder, uncommitted, and Git will not pull over it. Once the pull request is merged, replace your copy with the merged one:

```bash
rm .agents/skills/<slug>/SKILL.md && git pull
```

## Workflow file format

Each workflow lives in `.agents/skills/<slug>/SKILL.md` with YAML frontmatter (`name`, `description`), a fenced `panoptes-workflow` JSON block (schema version 2), and an optional generated commands block:

````markdown
---
name: "my-workflow"
description: "Short description of the workflow."
---

```panoptes-workflow
{
  "version": 2,
  "title": "My workflow",
  "entry": "plan",
  "separateAuthors": true,
  "steps": [ ... ],
  "edges": [ ... ]
}
```

<!-- panoptes:commands ... -->
...
<!-- /panoptes:commands -->
````

Only the `panoptes-workflow` block and the `<!-- panoptes:commands -->` section are updated on save; all other frontmatter and prose are preserved as-is. Legacy skills without a `panoptes-workflow` block open read-only and can be explicitly converted with a pasted v2 JSON block.

## Development & tests

The test suites under `tests/` exercise storage guards, validation rules, commands generation, and full headless Tern sessions in isolated scratch sandboxes:

```bash
python3 tests/p1.py
python3 tests/p2.py
python3 tests/p3.py
python3 tests/p4.py
python3 tests/pulls.py
python3 tests/checkouts.py
python3 tests/commands.py
python3 tests/grades.py
python3 tests/harness.py
python3 tests/reload.py
python3 tests/start.py
python3 tests/studio.py
python3 tests/templates.py
```

Run suites one at a time so headless Tern startup stays within its 50 ms UI budget.

## License

[MIT](LICENSE)
