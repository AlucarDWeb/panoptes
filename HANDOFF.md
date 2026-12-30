# Panoptes Handoff — UX Audit & Overhaul Plan

Start with `PLAN.md` for architecture/security boundaries. This handoff gives the next agent the exact current state and the **full UX overhaul implementation plan** requested by the user after auditing Panoptes live on Metis.

---

## 0. Status — overhaul implemented (2026-12-26)

Phases 1–5 below are done and merged. Sections 1–3 are kept as the original audit and plan: they describe the *old* UI and its state then. What differs from the plan or is easy to trip over:

- **New files**: `controls.luau` (shared buttons/fields), `tests/studio.py` (above-fold check, model picker, custom selector and effort edits with a fake catalog).
- **Removed**: the v1 `Draft` screen, `create_v1`/`workflow.preview`, `move-step`. Version 1 files open in the same flowchart and are rewritten as v2 only on Save.
- **`+ Next step`** on a step whose only link is a plain `Always` goes in the middle of that link, so the graph stays valid.
- **Review & save** shows the diff above the graph.
- **UI keys are limited to 128 bytes** per path: build them with `controls.short_key` or an index, never from a raw selector or path.
- **Decisions by complexity**: links carry `grade` (`easy`/`medium`/`hard`) and Builders may too; see P2 in `PLAN.md`. `workflow.use_grades` converts old `when`/`author` rules. `tests/grades.py` covers this and ID renaming.
- **Metis factory skill**: agents read each binding from the frozen workflow block (roles by `role`, builders by `grade`, reviewers by the complexity links of `review-route`). `resolve-model.py` was removed on 2026-12-27; older mentions of it below are history.
- **Intelligence scores** (`IQ 61`) come from the `int` field in omp's private `~/.omp/agent/models.db`, opened read-only: `omp models --json` leaves them out. If omp changes that cache, the scores disappear and nothing else breaks.
- **Export SVG** (Flow heading, for saved workflows, read-only snapshots and drafts): `svg.luau` redraws the shared layout as a standalone file with fixed light and dark colours. `storage.py` `export_svg` writes it to the Downloads folder as `<slug>.svg`, then `-2`, `-3`…; it never replaces a file and never writes to the repository. A change to the cards in `flow-map.luau` needs the same change in `svg.luau`. The model lines and card boxes are already shared: see «Flowchart cards».
- **Test polling**: `until` in `tests/p1.py` polls every 100 ms. At 30 ms the queries starve headless Tern's own `docs:edit`/`docs:save`, and saves appear to hang.
- **Clicks in tests**: `wait MS` moves only the app's clock. After a click, poll or leave real time (10 ms was enough even with Pi's 461 models), or you read the page from before. A click sent while the page is still moving, for example because an error bar has just gone, hits what is beside its target: wait for the bar to go first, as `type_model` in `tests/harness.py` does.
- **The page has 50 ms for each call, compiling included.** Tern's manual says that compiling a module does not count, but for a pane it does (measured on 2026-12-30 with Tern 1.0.7). One `graph-ui.luau` of 92 KB took 28 of about 37 ms on an idle machine, so the pane failed as soon as it ran a third slower. Now `load_graph` in `ui.luau` requires one module per timer call, in the order of `parts`: `labels`, `flow-order`, `flow-layout`, `flow-map`, `inspector`, `graph-ui`. A new page module goes in `parts` after those it needs, in `plugin.toml` and in `PACKAGE` in `tests/p1.py`. Keep each under about 35 KB; `flow-layout` and `inspector` are the slowest, around 10 ms. `tests/start.py` opens the pane in one Tern at half speed. It holds at 40% of the processor; below 30% it can still fail.
- **To test under load, slow one Tern down**, as `tests/start.py` does, instead of opening many: on 2026-12-30 twelve of them took about 8 GB of the owner's 14.
- **Run at most three or four suites at once.** On a saturated machine Tern reports `UI initialization exceeded 50ms` when opening the pane. Measured with eight Terns: 5.4% of opens before the overhaul, 7.8% after; 0 of 470 for both on an otherwise idle machine. On 2026-12-29, 1 of about 500 with eight Terns, both without and with the choice of harness. A suite that cannot find `#pa-path` right after the start usually met this: run it again alone.

---

## 1. State Before the Overhaul

### Installed & Running
- Repo: `/home/waldganger/Dev/panoptes`.
- **Live Tern link (user-authorized)**: linked in `~/.config/tern/plugins` via `tern plugin link /home/waldganger/Dev/panoptes`. After editing Panoptes files, run `tern plugin reload panoptes` (with `TERN_CONFIG_DIR`/`TERN_DAEMON_SOCKET` unset) to push updates to the user's live Tern window.
- **Metis worktree** (removed since; the skill is now on Metis's `main`): `/home/waldganger/Dev/metis-worktrees/panoptes-p4` (detached at `e297f0e6`). `.agents/skills/metis-code-factory/SKILL.md` now contains the full 13-step, 21-link **Metis Code Factory** workflow (Coordinator → Orchestrator → Researcher → DeepSeek/Sol builders + gates + post-review fix loops → PR/blocked), split cleanly between the `panoptes-workflow` JSON block and operational prose (including continuous Tern To-Do board intake). `resolve-model.py` supports `role`, `engineer`, and `review` (8/8 tests pass in `test_resolve_model.py`). Do **not** modify Metis during the Panoptes UX overhaul.

### Implemented Capabilities
- **Core & Storage (`storage.py`, `storage.luau`, `window.luau`)**: P1–P4 verified; symlink-safe fd-anchored operations; revision & native-editor conflict guards; `op="sources"` / `op="select-source"` for Git worktrees (read/write, verified via `--git-common-dir`) and unattached local branches (read-only pinned commit snapshots via `git ls-tree` + `git cat-file`, max 128 KiB, symlinks excluded); `op="models"` fetching authenticated logged-in models from `omp models --json` (returns 63 models across `openai-codex`, `opencode-go`, `stencil` on this machine).
- **Graph Engine (`graph-ui.luau`, `roles.luau`, `workflow.luau`, `editor.luau`)**: Sugiyama longest-path branching flowchart with virtual waypoints, bilateral return lanes, 1:1 pixel SVG wires/arrows/animated pulses (`prefers-reduced-motion` aware), clickable `ui.canvas` edge pills, 8 role presets (`Step`, `Builder`, `Reviewer`, `Orchestrator`, `Coordinator`, `Researcher`, `Scout`, `Auditor`) mapped onto the 3 semantic `kind`s (`task`/`author`/`review`), step skills (`1–8` slugs), read-only step/link inspection in `Saved` mode, inline model picker + effort pills, and 12-op Carly workflow building (`proposal.luau`, `carly-host.luau`, `carly-window.luau`).
- **Passing Headless Test Suites**:
  - `python3 -B tests/p1.py`
  - `python3 -B tests/p2.py`
  - `python3 -B tests/p3.py`
  - `python3 -B tests/p4.py`
  - `python3 -B tests/checkouts.py`
  - `python3 -B tests/studio.py` (added by the overhaul)
  - `python3 -B tests/reload.py` (real reloads: saves inside the loaded plugin folder, drafts, conversion)
  - `python3 -B tests/harness.py` (omp, Pi and Claude Code in the picker) and `python3 -B tests/commands.py` (the commands written in the skill)
  - `python3 -B tests/start.py` (the pane opens in a Tern at half speed)

### Non-Negotiable Invariants (Preserve Across Overhaul)
1. **Security & filesystem safety**: Never weaken `storage.py` symlink/path/revision/common-git-dir/snapshot guards, `window.luau` native-editor conflict check, or `panoptes-save://` explicit human-save gating.
2. **Diff before disk write**: Saving a workflow edit or creation MUST still pass through a human-verified preview/diff step (`check` / `check-update` → explicit `Save` click).
3. **Carly privacy**: `plugins.panoptes.draft` stays minimized & read-only (no step titles, instructions, or file contents leaked); `propose` stages revision-bound proposals requiring explicit human `Apply to draft`.
4. **Schema compatibility**: Keep `panoptes-workflow` v2 JSON format (`version`, `title`, `entry`, `separateAuthors`, `steps` with `kind`/`role`/`model`/`skills`/`instructions`, `edges`) 100% compatible with existing saved skills.
5. **Visual verification**: Always inspect real Tern screenshots (light + dark, `1440×900` + narrow `610×980`, plus Reduce Motion) before declaring done.

---

## 2. UX Audit Findings (Why the Current UI Fails)

Observed across all 6 screens (`Welcome`, `Saved`, `Edit top`, `Edit scrolled`, `Draft`, `New studio`) at `1440×900`:

1. **The flowchart is buried below ~500px of chrome**: Opening `metis-code-factory` shows top bar + secondary status bar + Title/controls row + 2-row `Roles & models` panel + full-width `Reviewers` panel — pushing the actual diagram below the fold (only 1.5 nodes visible).
2. **Redundant `Reviewers` panel & fragmented model editing**:
   - `Reviewers` consumes ~200px permanently to duplicate 2 conditional edges already visible on the flowchart.
   - Models are edited in 3–4 inconsistent places (`Roles & models` cards, step inspector, and a special inline inspector that teleports inside `Reviewers` when clicking its `Edit` button).
   - `Roles & models` card inputs truncate selectors (`openai-codex/gpt-6.3-…`, `opencode-go/deepseek-…`), hiding the actual model name.
3. **`Block self-review` (`separateAuthors`) is prominent jargon**: Placed as a primary blue toggle next to `Title` and `Add step` on every workflow (even workflows with no builders/reviewers). It is a workflow policy setting, not a primary toolbar action.
4. **Split, incoherent workflow creation flow**: `+ New workflow` opens a legacy v1 horizontal 2-step `Draft` screen with a giant `Design with Carly` banner; clicking `Open full studio` jumps to a completely different v2 screen where `Design with Carly` disappears from the top and hides at the bottom of the right inspector below the fold.
5. **Skill picker mixes workflows and plain docs**: `Select workflow 21` lists 21 skills identically (`apple-aso`, `hig`, `uikit`, …) when only 1 (`metis-code-factory`) is actually a Panoptes workflow. No grouping or search.
6. **Redundant double header + verbose path chrome**:
   - The folder path input permanently eats >50% of the top bar width even though users rarely type paths manually once bound.
   - Worktree label shows `Detached · e297f0e` instead of the recognizable worktree folder name (`panoptes-p4 · e297f0e`).
   - Status bar below repeats the active workflow slug (`metis-code-factory`) a second time; in `Draft`/`New`, both the picker and `+ New workflow` button say "New workflow".
7. **Overcrowded step inspector & awkward graph authoring**:
   - `Move up` / `Move down` have almost no visible effect on a topologically layered DAG.
   - `Use <Role> template` renders as a prominent blue button even when instructions are already customized or already match the template.
   - `Model` label + `Choose model ▾` button + text input read as two separate controls instead of one combo selector.
   - Adding the next connected step requires scrolling to the bottom, clicking `Add link` (which picks an arbitrary target), then editing endpoints.

---

## 3. Target UX Architecture & Implementation Plan

### Phase 1 — Unified Single Header & Smart Pickers (`storage.py`, `host.luau`, `ui.luau`, `pane.css`)
- **Collapse the two top bars into one clean studio bar** (sticky at top of viewport, ~48px):
  - **Left cluster**:
    - Compact brand icon (`Panoptes`).
    - **Repo / Worktree pill trigger** (`[● panoptes-p4 ▾]` or `[● main ▾]` or `[● feature/audit · RO ▾]`): shows branch name, or for detached worktrees **`<basename(path)> · <sha7>`** (e.g. `panoptes-p4 · e297f0e`). Clicking opens the **Repository & Branch popover** containing:
      1. Folder path input + `Switch` button (moved inside the popover once a checkout is bound; on the initial unbound screen before any folder is opened, keep the centered folder input directly visible).
      2. **Worktrees** list (title = branch or folder basename + short SHA; subtitle = full path).
      3. **Local branches · Read only** list.
    - **Workflow picker** (`[metis-code-factory ▾]`): popover has a live **filter input** at the top and groups skills into two sections:
      1. **Workflows** (skills containing a valid `panoptes-workflow` block — detected during `list` in `storage.py` by a lightweight scan for the `panoptes-workflow` fence, returning `{ slug, kind = "workflow" | "skill" }` while keeping `skills` list backwards-compatible or adding `workflow_slugs` map).
      2. **Other skills (read-only)** (collapsed or clearly separated below, dimmed icon).
  - **Right cluster** (single contextual action zone — no duplicated second toolbar):
    - In **Saved** mode: `[Edit]` (primary) + `[+ New]` (hidden on read-only snapshots; show compact amber `Read only · <branch> · <sha7>` pill instead).
    - In **Edit / New** mode: `[Ask Carly]` button (toggles compact Carly prompt bar right under the header — accessible from anywhere, never hidden at bottom of inspector!) + `[Cancel]` + `[Review & save]` (primary).
    - In **Preview (Check changes)** mode: `[Back]` + `[Save]` (primary).

### Phase 2 — Flowchart-First Workspace with View Switcher (`ui.luau`, `graph-ui.luau`, `host.luau`, `pane.css`)
- **Make the flowchart immediately visible above the fold** on open (both `Saved` and `Edit`):
  - Replace the stacked `Roles & models` + `Reviewers` panels with a **compact segmented view bar** directly inside the workspace header (1 single ~36px row):
    - **`Flow`** *(default)*: full-bleed branching flowchart + sticky right inspector (only shown when a step/link is selected in `Saved`, or always beside the graph in `Edit`). Zero vertical waste above the graph.
    - **`Models` (`<N>`)**: clean, full-width **table/list of every role/model-bearing step** (columns: Role badge + Step title | **Full model selector + friendly name, never truncated**, clickable to open the logged-in `omp` picker | Effort dropdown/pills). One unmistakable place to swap models across the whole workflow at a glance without scrolling or truncation.
    - **`Settings`** *(in Edit / New mode; or read-only summary in Saved)*:
      - Workflow **Title** (and **Short name** + **Description** when creating a new workflow).
      - **Self-review protection** (`separateAuthors`): checkbox/toggle with 1-line explanation: *"Block saving if any path lets a model review code it authored as a Builder."* Default `true` for workflows with Builder + Reviewer steps; hidden from the main flow chrome.
      - **Review routing summary** (compact list of `With / Without <author>` routes, clicking any route jumps to `Flow` with that edge selected in the standard right inspector — eliminates the schizophrenic 4th inspector inside `Reviewers`).
- **Delete the permanent `Reviewers` full-width section** from above the flowchart.
- Keep `Add step` as a crisp floating/header button right on the **Flow canvas header** (`+ Add step`) so it sits directly where you use it.

### Phase 3 — Single Unified Creation Flow + Always-Reachable Carly (`host.luau`, `ui.luau`, `carly-host.luau`, `editor.luau`)
- **Eliminate the legacy 2-step horizontal `Draft` screen**:
  - Clicking `+ New` immediately opens the **unified v2 studio** (`create = true`, 2 starter steps `Prepare → Review` already rendered on the flowchart, with Title / Short name / Description editable in a compact top strip or `Settings` tab, plus inline Short name prompt if empty on `Review & save`).
  - **Unified Carly Assistant drawer** (collapsible bar right under the sticky header, toggled by `[Ask Carly]` and **open by default** on `+ New`):
    - Single prompt input (`"Describe phases, roles, gates, retries, or changes…"`) + `[Ask Carly]` button.
    - Works identically for **creating** a new workflow from scratch and **modifying** an existing workflow.
    - Staged proposals (`Before / Proposed` diff + `Apply to draft` / `Discard`) render right inside this same top drawer so the user sees the proposal immediately above the flowchart.
  - Remove the redundant `Carly assistant` block from the bottom of the right inspector.
  - *Compatibility note*: `workflow.preview` (v1 serializer) can stay in `workflow.luau` if needed for reading/upgrading v1 skills, while new workflows created via UI save cleanly as v2 (check `tests/p1.py` — update P1 to verify unified creation + `omp render-system --print` discovery).

### Phase 4 — Streamlined Step & Link Inspector (`graph-ui.luau`, `editor.luau`, `pane.css`)
- **Unified Model selector control**:
  - Single visual combo control: displays the selected model's **friendly name + provider/model** (or `"No model — click to choose"`), with an inline `▾` affordance; clicking anywhere opens the searchable logged-in `omp` picker (grouped by provider, with `↻` Refresh, `Clear`, and an explicit `"Use custom selector…"` option/fallback when typing a non-catalog selector).
  - Keep 1-click **Effort pills** (`low` / `medium` / `high` / `xhigh` / `max`) directly underneath when the model declares `thinking` levels, plus free-text fallback.
- **Step actions cleanup**:
  - Add **`+ Next step`** primary helper action on a selected step (creates a new step AND links `current → new` in 1 click, selecting the new step!).
  - Keep `Add link`, `Set as start`, and `Delete step` (destructive red tint).
  - **Remove `Move up` / `Move down`** buttons (meaningless on a Sugiyama DAG; ordering is determined by edges).
- **Instructions polish**:
  - Demote `Use <Role> template` to a subtle ghost link, and **only render it** when `step.instructions` is non-empty AND differs from the role's default template (or when empty and the user wants to insert it).
- **Model loading feedback**:
  - Show a subtle `"Loading models…"` indicator on the model selector while `models_loading` is true instead of a static `"Choose model ▾"`.

### Phase 5 — Test Updates, Visual Proof & Live Reload
1. **Update headless Tern tests** (`tests/p1.py`, `tests/p2.py`, `tests/p3.py`, `tests/p4.py`, `tests/checkouts.py`) to match the unified UI while keeping **every single behavioral & security assertion intact**:
   - Path/symlink escapes, revision stale checks, native editor conflict guard, `omp render-system --print` discovery (`p1.py`).
   - Self-review witness (via `Settings` toggle), branching layout, role presets, skills, logged-in `omp` model picker, `+ Next step`, `Models` tab full-name editing, read-only step/link inspection (`p2.py`).
   - Carly privacy (`draft()` minimized), invalid/stale proposal rejection, Carly-assisted workflow creation + edit via top drawer, manual approval (`p3.py`).
   - Explicit legacy conversion, review routing inspection/editing via `Flow` & `Settings`, byte-identical prose/frontmatter preservation (`p4.py`).
   - Worktree switching (showing `<basename> · <sha7>` on detached worktrees), read-only pinned branch snapshots, `storage.py` guards (`checkouts.py`).
2. **Visual screenshot audit** (mandatory before finishing):
   - Capture & inspect screenshots at `1440×900` (dark + light) and `610×980` (dark + Reduce Motion) on `metis-code-factory` (read-only!) for:
     - `Saved` → **verify ≥60% of viewport height is the flowchart on first paint!**
     - `Edit` (`Flow` tab with step selected + model picker open)
     - `Edit` (`Models` tab showing all 7 roles with full un-truncated model names)
     - `Edit` (`Settings` tab showing `Self-review protection` + review routes)
     - `+ New` (unified studio with Carly prompt bar open)
     - Repo/Worktree popover & Workflow picker popover (Workflows vs Other skills)
3. **Reload live Tern**:
   ```bash
   unset TERN_CONFIG_DIR TERN_DAEMON_SOCKET TERN_CONTROL
   tern plugin reload panoptes
   tern plugin list
   ```

---

## 4. Key File Map

| File | Responsibility |
|---|---|
| `storage.py` | Safe filesystem ops, Git `sources`/`select-source`/snapshots, `omp models --json` (`op="models"`), skill discovery (add lightweight `panoptes-workflow` detection for picker grouping) |
| `host.luau` | Block state, event routing, view tab state (`flow` / `models` / `settings`), Carly drawer toggle, async model loading, snapshot read-only enforcement |
| `ui.luau` | Single unified top bar, repo/worktree & grouped workflow popovers, view switcher, unified studio (removing v1 `Draft`), top Carly drawer, preview/diff screen |
| `graph-ui.luau` | The `Flow`, `Models` and `Settings` views of one workflow |
| `flow-order.luau`, `flow-layout.luau`, `flow-map.luau` | Flowchart: row and place of each step; pixels, wires and labels; drawing |
| `inspector.luau`, `labels.luau` | Step and link inspector with the model picker and effort pills; shared wording |
| `editor.luau` | Pure draft mutations (`add-next-step`, `pick-model`, `pick-effort`, `role`, `skills`, etc.); remove unused `move-step` if no longer exposed |
| `roles.luau` | 8 role presets, default instructions, skill/model hints |
| `workflow.luau` | Schema parse/validate/serialize, self-review reachability witness (`separateAuthors`), v1→v2 upgrade |
| `proposal.luau` | Carly 12-op patch validation & diff generation |
| `carly-host.luau` / `carly-window.luau` | Minimized Carly read-only bridge & `plugins.panoptes.propose` |
| `pane.css` | All styling (native Tern theme tokens only; verify Gruvbox/Nord + light/dark + Reduce Motion + `≤760px`/`≤720px` responsive rules) |
| `tests/p1.py`–`p4.py`, `tests/checkouts.py` | Isolated headless Tern test suites (run with `python3 -B tests/<name>.py`) |

---

## 5. Rules for the Next Agent

- Finished work goes to `main` through a pull request, never directly. Do **not** touch Metis files or launch Code Factory agents unless explicitly asked.
- Work in a worktree of its own: the live Tern loads the main checkout and reloads Panoptes at every change there, a `git pull` included. Ask before that.
- Keep all tests isolated (scratch `TERN_CONFIG_DIR`); only use `tern plugin reload panoptes` at the very end to refresh the user's already-linked base Tern plugin.
- Remember: in `tests/p1.py:sandbox()`, `omp models --json` returns `[]` because `HOME` and `DBUS_SESSION_BUS_ADDRESS` are stripped; to test multi-provider logged-in models deterministically in isolated tests, pass a tiny `omp` wrapper ahead in `PATH` or verify against real `HOME` + `DBUS_SESSION_BUS_ADDRESS` with isolated `TERN_CONFIG_DIR`.

## Repeat until it passes

- A Fail link has a **Repeat** choice: `Up to a limit` (1–16, needs an `Out of tries` link) or `Until it passes`, stored as `"maxRounds": "unlimited"`. The second has no `Out of tries` link and is refused on other results: the Pass link is the way out.
- Carly can propose `"unlimited"` too.
- "Saved" and "Exported" notices disappear by themselves; errors stay.

## Auto-merge

- Settings has an **Auto-merge pull requests** switch, stored as top-level `"autoMerge": true`; off leaves no field. It needs Self-review protection and at least one Reviewer step. Carly can neither see nor change it.
- Panoptes only stores the choice. The Metis skill's «Auto-merge» section defines when the factory may merge.

## Backup model

- A step's `model` may hold `backup: {selector, effort}`, for when the main model's plan is out of quota. It must be a different model. It can be chosen in the Flow inspector and, per row, in the Models view (picker `role:<step id>/backup`), once the step has a main model; the editor addresses it as `<step id>/backup`.
- Self-review protection counts main and backup models, for authors and reviewers alike: a graph where a backup could review its own work is invalid.
- A Carly `set_model` proposal keeps the backup, unless it became the main model.
- Panoptes only stores the choice. In Metis, the factory skill tells the agent to use the backup when a quota error stops the step; there is no resolver script.

## Harnesses

- omp runs a model unless it has `harness: "pi"` or `harness: "claude-code"`, on the main model or on the backup, each on its own. omp is never written, so older workflows keep their bytes. `harnesses.luau` has the names and their order, for the host and for the page.
- The picker has one tab for each harness (`draft.model_harness`). It opens on the harness of the model set now; a model, picked or typed, gets the harness of the open tab. Looking at another tab changes nothing.
- There is no setting for the harness of the agent that runs the workflow, on purpose: whether a step is a subagent or a Tern tab depends on who starts it, and in Metis a step (the task orchestrator) starts other steps. Agents know their own harness from their system prompt. See «Commands in the skill».
- `pi_models()` in `storage.py` asks Pi over RPC (`get_available_models`, about a second, no prompt, no tokens). Pi lists every model of a logged-in provider, 461 on this machine and 409 of them OpenRouter's, so the picker shows 50 for each provider and the filter finds the rest. A listed model can still fail: on 2026-12-29 the `opencode-go` login of Pi was refused (401).
- If a harness's list fails, only its tab says so. Without the program its tab is empty and says how to get it.
- Claude Code only takes full names, `anthropic/claude-…`; short names such as `opus` move to newer models.
- `claude_models()` in `storage.py` gets models and efforts from Claude Code's start-up handshake, which sends no prompt and costs no tokens. The handshake is not a documented interface: check it after a Claude Code update.
- Quota: the same handshake answers a `get_usage` control request with `rate_limits.five_hour` and `seven_day` (`utilization` in percent, `resets_at`). Nothing uses it: Metis's agents move to the backup on the quota error itself.
- Self-review protection compares models by name, across harnesses and providers: the last part of the selector, without a date (`-20261214`, `-2026-12-14`, `-12-2026`, `-12-14`, `-1214`), and for OpenRouter without the suffix (`:free`). Elsewhere a tag can be another model (`ollama/x:8b`), so it counts.
- Claude Code does not read `.agents/skills`. The inspector names a step's skills missing from `.claude/skills` (repository or home); it is a warning and does not block Save. Branch snapshots do not have the check.
- Tern limits a Carly export's `doc` to 1024 bytes; `propose` is at 1022. Over the limit the whole plugin fails to load.
- Tests never run the real `pi` or `claude`: `sandbox()` points to `<work>/bin`. The suite is `tests/harness.py`.

## Commands in the skill

- At every save `commands.luau` writes the part «Commands» between `<!-- panoptes:commands: … -->` and `<!-- /panoptes:commands -->`: the exact command of each step and backup, when a step is a subagent and when a Tern tab, how to wait for it and how to continue it. It depends only on the graph, names only the harnesses in use, and goes away when no step has a model. The rest of the file stays the person's.
- The first save puts it right below the workflow block, above the guide. If someone moves it, it stays there. Older files get it at their next save. It says that it wins over other text in the file, because older guides still tell agents to start steps with `claude -p`.
- `preview_update` returns the JSON, the commands and the text between them as one edit (`span`), so `storage.py` still checks and writes one stretch of the file. Damaged, repeated or misplaced marks stop Save and say what to delete. A draft kept from before this feature saves only the JSON.
- **The rule**: the step's harness is the one of the agent that starts it → its own subagent; another one → a visible Tern tab. Claude Code always gets a tab, because its subagents take only short model names. So does a step that starts other steps. Agents are told never to start a step as a hidden process, with `-p` or `&`: the owner wants to see them.
- Measured on 2026-12-29, and the reason for much of the text:
  - omp 19.8.16: the `task` tool takes `provider/id:effort`, but only for models omp is set up to use (chat roles, the agent's own, the parent's); for the others the text says to use a tab. Its prompt lists each approved model with one effort. omp accepts the others too, but GPT-6.3 Astra never asks for them, even when told that it may, and opens a tab; DeepSeek and Luna do ask. To keep such a step a subagent, give its exact model and effort a role in the owner's omp settings (`modelRoles`; roles in project settings do not count). With three added roles Astra started all four omp steps of the Metis factory as subagents, two runs out of two; without them, only one step. `write` to `agent://<name>` continues a subagent. A command can run for 300 seconds, so each wait lasts 240.
  - Pi 1.12.0 with pi-subagents 0.91: the `subagent` tool takes the same form; without the effort the subagent ran at Pi's default level (`high` here), not at the step's. With codemode on, as here, the session has only `subagent` and `subagent_wait`: `subagent_resume` must be called from a script. A continued subagent keeps its model and effort and gets a new ID. Pi's `reviewer` has no shell. Its documentation says that a subagent started with `async: false` is stopped after 30 minutes, and that one in the background of an interactive session has no limit, so the text asks for the background. This was not measured: the trial with a 33-minute step was stopped before its end. `subagent_wait` comes back after 30 minutes with the work still going, and also when one tool call stays open for more than four minutes, unless `stopOnAttention` is false. Background subagents go on even after the tab of the agent that started them is closed.
  - Tern: `tern agents wait` ends with 124 when the time is up and 1 when the agent is gone. An agent that has just started counts as idle, so only the report file says that a step is done. omp draws on a surface of Tern, so `tern capture` prints nothing for it without `--surfaces`; `tern agents transcript` prints nothing for Pi. A spent quota leaves the agent idle, with the error only on the screen.
  - Pi and Claude Code ask once for each folder whether to trust it. Tern shows the question to the person, and no command answers it. In Pi, trusting the parent folder covers every worktree in it.
- Tried with real agents on a toy workflow (write, a review that fails once, write again, review, log): 14 runs, six started by omp and eight by Pi; 13 ended as they should. Two mistakes of the Pi runner led to a correction of the text: it dropped the effort, and it started a new subagent instead of continuing the first. After that, four runs out of four continued it. A Claude Code tab was tried alone, two rounds each for a task and a review.
- The run that failed: the omp runner, DeepSeek V4.1 Flash through `opencode-go`, read the workflow and then began to decode a string that nobody had given it. The string is nowhere in its input, so the fault is the model's or the provider's. Metis's coordinator uses the same model.
- A spent quota was tried with a review step on Stencil, whose weekly limit was really used up. Three runners out of three (GPT-6.3 Astra and DeepSeek in omp, Haiku in Pi) read the 429 in the tab and went on with the backup in the same round, once in another harness. In omp both first asked for a subagent, were refused because of the model, and opened a tab as the text says.
- A step that starts other steps was tried twice, with the new text of the Metis factory on a toy repository: DeepSeek as coordinator, a task orchestrator in a Tern session of its own, a researcher in omp, a builder and a reviewer in Pi, and a review that fails once. With GPT-6.3 Astra in omp as the orchestrator all three were tabs, with Opus 5.6 in Pi the last two were its subagents. Both runs ended as they should in under five minutes: the second round continued the same builder and reviewer, every tab was closed, and the card went to Done.
- Not tried with real agents: a whole workflow with a Claude Code step.
- `tests/commands.py` runs the shell commands of the text in bash and zsh, with stand-ins for `tern` and `sleep`.

## Run guide and first own workflow

- `guide.luau` is the text «How to run it» that every new workflow gets below its block: how to follow links, retries and complexity, use a backup, and when to stop. It does not depend on the graph. How to start and continue a step is in «Commands in the skill». After creation it belongs to the person: updates and conversions never touch it, so older files do not have it.
- Tried on 2026-12-27 in a scratch repository: Sonnet, given only the file, ran a four-step workflow with a Claude Code builder and an omp reviewer, twice out of three. In the first try the nested `claude -p` hung without output; the cause is unknown and it did not happen again.
- **Roles come first.** Until 2026-12-27 the runner did the entry step itself when it already ran on its model. The owner found it unclear who did what, and asked for explicit roles. Now «You are the runner» stands above the block (`preview_new_v2` in `workflow.luau`), a step with a `model` always goes to a new agent, and the guide opens with a role table and a plan to show. Tried once with the same runner on a toy repository and a one-line request: all four agents ran on their models, in order, and the user's uncommitted file stayed out of the commit.
- Lessons of the first `fix-bug` run (2026-12-27, PR #5): its runner started Reproduce with read-only tools, which took over 12 minutes and could not reproduce anything, and nearly lost the report while checking a silent process. Now only `kind: review` runs without commands.
- `maxRounds` counts how many times a link is taken: with 2, the third failure exits. The interface says «2 retries».
- Carly can change a step's ID with `rename_step`, and is told not to repeat limits in instructions.
- `.agents/skills/panoptes-dev` is Panoptes's own workflow, created by the owner with Carly. Its IDs, two contradictory sentences and the guide were corrected by hand.
- On 2026-12-30 `panoptes-dev` and `fix-bug` got the current guide and, by a save in Panoptes, their «Commands». Before that they still told agents to start steps with `omp -p` and `claude -p`. Neither has run since.

## Flowchart cards

- The step ID and the model are on separate lines. The model line (harness · short name · effort) is never cut: `wrap` in `flow-layout.luau` splits it, and the pane and the SVG export draw the same `box.lines`. A long step ID or title can still be shortened.
- A row is as tall as its longest model line needs. `CARD_H` (81) and `LINE_H` (12) in `flow-layout.luau` add up the fixed heights in `pane.css`: change both together. Tern ignores inline `style` attributes.
- Done on 2026-12-27 with the `panoptes-dev` workflow: Sonnet built it, DeepSeek ran the gate, Opus reviewed; both passed the first time. The tests are the five `s1_`…`s5_` functions in `tests/studio.py`.
- Known and accepted: wrapping assumes that a mono character is at most 0.62 of the font size, so a wider font could overflow; the last line can start with "·"; a wide link label beside a very tall row may be partly covered by a card; `check_wires` accepts a wire that ends on any card, not only on its own.
- `cd` in this user's zsh runs `eza` (`chpwd` in `.zshrc`), which hung in Claude Code's shell. Tell agents not to use `cd`. It may also explain the nested `claude -p` that hung in «Run guide and first own workflow»; not verified.

## Workflow templates

- `templates.luau` holds the starting points; the host builds the graph and the page lists them. Adding one means one entry in `templates.list` and one line in `TEMPLATES` in `tests/templates.py`, which saves each of them.
- Templates have no models. Only Builders and Reviewers need one to save; the agent that runs the workflow does the other steps itself.
- `draft.template` is set only while the steps and links are untouched. The first edit, or an applied Carly proposal, clears it and hides «Start from».
- Not done: templates saved by the user, and applying a template to an existing workflow.

## Reloads

- Tern watches the plugin's folder, so saving a skill of Panoptes itself reloads Panoptes. The block's `save` returns what must survive and `init` restores it: a new field of the state that matters after a reload must be added to both.
- `saving` is set from the Save click until the file is open again. If the reload comes in between, `resume_save` reads the file and either shows «Saved» or keeps the preview with an error. It never writes. `tests/reload.py` covers both.
- Not kept: Carly requests (their grants die with the worker, so the draft says «Expired») and the model list, which is fetched again.
