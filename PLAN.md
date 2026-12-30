# Panoptes — development plan

**Status (2026-12-30):** P1–P4 are done, except for one P4 check that no run has met (see
its result). P6 waits for one review run by Pi. P5 waits until the owner makes the repository
public. The owner tried Carly live when creating `panoptes-dev` with it (P3). Native Tern
plugin, independent of Metis.

## Product contract

Panoptes is a Git-native editor and validator for workflow contracts that coding
agents consume. The `SKILL.md` in the repository is reviewable in a PR and usable
by its workflow consumer without Panoptes open.

Open Panoptes in a dedicated Tern tab. Choose a repository, then create, inspect,
or edit workflow skills. The editor shows a workflow list, an interactive graph,
and an inspector for steps, transitions, model selectors, and review routes.
Manual editing works without AI. Carly can suggest a change to the current draft;
only the human-facing Save action can persist it.

Panoptes configures workflows. It does not execute them, launch their agents, change
provider settings, or run Git writes. No scheduler, webhooks, or run dashboard.
Runtime state belongs to the workflow coordinator. A saved change applies to a
future run, not the configuration of a run already in progress.

## Product proof

[Roost](https://github.com/zerx-lab/Roost) already offers step models, AI-assisted
authoring and automation from `workflows.toml`. A graph, Markdown storage and an
AI helper are not enough to distinguish Panoptes. Show the execution path that
breaks a rule, offer a correction as a reviewable diff, and prove that the consumer
enforces the saved policy when Panoptes is closed.

Code Factory is the reference case: DeepSeek starts a medium slice, but Sol takes
over after repeated gate failures. A review route based on the initial rating
would send the mixed-author PR to Sol. Panoptes must identify that path, name the
self-review conflict and validate a route to Astra instead. The workflow consumer
must dispatch review from the resolved code-author models, not the slice rating.
P1 remains the create, save and reopen check; the validator and runtime proof
belong to P2 and P4 respectively.

## Storage and trust boundary

- Use a native Tern package: `plugin.toml`, Luau, a restricted UI bundle and scoped
  styles. Keep filesystem work out of the rendering path. Use the desktop window
  entry for the document and Carly integrations. Develop against Linux first; check
  macOS before claiming desktop support there.
- Discover `SKILL.md` files under the selected checkout's `.agents/skills/`. For a
  new workflow, reserve a unique `.agents/skills/<slug>/` and create `SKILL.md` with
  `name` and `description` frontmatter, a short invocation guide and one fenced
  `panoptes-workflow` JSON block. That versioned block is the single source of truth
  for the graph, per-step instructions, model bindings and outcome routes. Keep
  node and edge IDs stable: only an explicit rename changes one, along with every
  link that points at it.
- A legacy Markdown skill without this block is readable but not editable as a
  graph. A future conversion must preview an explicit migration. An existing
  Panoptes skill is updated by replacing only its structured block. Do not rewrite
  its frontmatter or prose as a side effect of a graph edit.
- Restrict writes to the selected checkout and the selected skill. Reject malformed
  slugs, existing names on create, path traversal and symlink escapes. A stale draft
  cannot overwrite a file or editor buffer changed since it was loaded. Show the
  diff before saving. Use Tern's `cx.docs` for checked edits and document saves;
  use an exclusive reservation for new names so a second window cannot clobber one.
  A parse error or unknown schema version never triggers a write.
- Validate deterministically on the draft before showing a diff and again before
  saving. Reject duplicate IDs, missing endpoints, unreachable steps, ambiguous
  outcome routes, and loops without an explicit exit and bound. Enforce declared
  model-separation rules in review routes, including changes in authorship. An
  incomplete or invalid draft stays in the editor; do not generate a broken skill.

## Slices, in order

### P1 — Create a workflow skill from a Tern tab

Package the native Panoptes block. Choose a checkout, see its existing skills,
create a named two-step draft, preview the new Markdown, save it and reopen it in
Panoptes. Render the steps and their connecting edge. An existing name is an error,
not an overwrite or an invitation to use a suffix silently. Start with a synthetic
repository; do not change a Metis skill to make this path work.

**Acceptance:** headless Tern drives New Workflow → Preview → Save → reopen. The
saved `SKILL.md` is discoverable by `omp` from that sandbox checkout and reopens
with the same step IDs, edge and title. Attempting to create an existing slug or
escape the checkout writes nothing. The actual tab and graph are visually checked.

### P2 — Edit steps, models and outcome routes

Add graph selection, insertion, reordering, edge editing and an inspector. Select
a step node by pointer or keyboard to edit its multiline instructions: which gates
to run, what changes the step may make, and which checks it must perform. Store
the instructions on that step in the managed block. Panoptes previews and saves
these instructions without running them.
Model bindings hold exact provider/model selectors and effort; no implicit substitutions.
Represent conditional review routes and bounded correction rounds. Decisions go
by slice complexity (`grade`: `easy`, `medium` or `hard`), never by model: links
with the same outcome, one per grade. A grade without its own link follows the
next one up, never one below. A Builder may declare the grade it works at;
passing through it raises the slice to at least that grade, so a medium slice
taken over by the hard builder is reviewed as hard. Rules on an exact author
model (`when`/`author`) from older files still load and validate, and one action
replaces them with grades; the editor and Carly cannot create new ones.
The Review routing panel shows each case, its reviewer and the model binding.
Edit route opens that case's controls next to it without searching the graph.
Show the graph as a layered top-to-bottom branching flowchart: longest-path
ranking puts forward paths strictly downward with parallel branches side by
side, virtual pass-through channels avoid crossings, return/retry loops route
through a dedicated left lane, and every wire carries a directional arrowhead,
outcome-coloured animated pulse, and clickable label pill. Keep the inspector
beside the diagram; the selected step's outgoing links appear there as a short
"Links from this step" list and open the link editor, and clicking a wire or
pill on the diagram opens the link editor directly.
Cards always show the model and effort in full, in the pane and in the SVG export:
long names wrap and the row grows with them.
A new workflow can start from a template (Feature, Bug fix, By complexity, Research) or blank.
Templates never name a model, and the choice closes at the first edit so it cannot discard work.
Support 8 role presets over the 3 semantic step kinds (`task`, `author`,
`review`): Step, Builder, Reviewer, Orchestrator, Coordinator, Researcher,
Scout, and Auditor. Presets materialize default instructions and allow attaching
up to 8 skill references (`skills`) on each step in `SKILL.md` so consumers
stay self-contained. Show review routes as condition → reviewer flow cards.
A retry limit counts traversals of a transition and requires an explicit exit
when exhausted. Provide keyboard access for every graph edit; use native layout
transitions and respect Reduce Motion. Editing a P1 workflow upgrades its managed
block to version 2 on save. Do not introduce a separate file that can drift from
`SKILL.md`.

**Acceptance:** select a step, add a gate, an allowed change and a required check
to its instructions, then preview, save and reopen. Only that step's instructions
change and Panoptes runs nothing. Modify a model and a branch and verify the
updated graph survives the same round trip.
A synthetic DeepSeek → Sol handoff followed by review from Sol identifies the
violating path and blocks saving. Rerouting the mixed-author case to Astra passes,
while Sol stays eligible on the DeepSeek-only path. Prose outside the managed block
is byte-identical. Two drafts from the same revision cannot overwrite one another.
Validate the other storage error cases and verify the tab at normal and narrow
widths, with and without motion.

### P3 — Carly drafts a correction

Add an explicit Ask Carly action in the inspector. Export only a read-only view of
the draft and a way to submit a typed proposal tied to its revision. Show the change
and validation result before applying it to the draft. The integration exports no
save or launch capability; Carly's general Tern tools are separate. Ask Carly
shares the graph structure, roles, model bindings and route conditions, not
workflow titles, step instructions, checkout paths, credentials, logs or files.

**Acceptance:** inject a synthetic proposal through the same export in headless Tern.
A valid proposal changes only the draft after approval; a stale or invalid proposal
changes nothing. Separately try one real Carly request with user consent. Saving and
manual correction still work when Carly is unavailable.

### P4 — Exercise the workflow on Code Factory

Open Metis as a consumer checkout. Discover its legacy skills read-only. In a separate
Metis worktree, preview an explicit conversion of `metis-code-factory` to the managed
schema, then exercise a model or review-route change and reopen the document. Migrate
only the settings represented structurally; preserve governance, consent, gates and
legacy workflow files. Panoptes accepts an explicitly supplied version 2 graph
on conversion, never interprets legacy prose as executable configuration, and
inserts the managed block after the unchanged frontmatter. Align Code Factory
with the managed schema only as an approved Metis change; Panoptes remains
usable with synthetic fixtures and other repositories.

**Acceptance:** show the violating path in the editor, correct it, and save a diff
limited to the managed block. Both review routes and the mixed-author case survive
round-trip. Unchanged prose and legacy skills are byte-identical. Run the Code
Factory consumer against the saved skill from the approved worktree with Panoptes
closed: capture the resolved reviewer identity for the scheduled route, and verify
that a self-review route is refused before dispatch. Include an authorized real
run to show the corrected route in use. A simulated graph or a discoverable skill
alone is not runtime proof. Reopening or saving does not launch or alter a run.
Keep Metis-only inputs out of the public plugin package.

**Result (2026-12-29 and 30):** the factory ran four real Metis tasks from the frozen saved
skill, and the owner merged all four. Every review ran on `openai-codex/gpt-6-astra`, never an
author of the code. In one task the medium builder took over after three failed gates, and the
review followed the route of the raised complexity. **Not shown:** a self-review route refused
before dispatch. Panoptes does not save such a graph, and the script that checked it in Metis is
gone, so only the agents' instructions cover a file written by hand.

### P5 — Release readiness

Verify the package from a clean checkout, document Tern compatibility and install
instructions, choose the license with the owner, and review the public files for
private project references. Preview the package via Tern's isolated harness; link it
into the user's live Tern only with approval. Publication stays a separate owner
decision; if approved, publish the repository and optionally propose it to Awesome Tern.

**Acceptance:** a fresh Tern scratch profile loads the packaged plugin and passes the
create-and-reopen scenario. P4's runtime proof is recorded before presenting Panoptes
as a workflow policy editor. The README documents the tested platforms and exact
install command; the owner approves the license and public contents before publishing.

### P6 — Steps in omp, Pi and Claude Code (in progress)

On 2026-12-27 the owner moved this before the next factory run, which will mix harnesses.
That run also tries the new rules: backup models, `check-pr.py`, the single board, at most
three reviews, and Gherkin scenarios. On 2026-12-29 the owner added Pi, which may take the
place of Claude Code in Metis, and asked that Panoptes write the commands of each step.

**Done in Panoptes:** a harness on each model and backup, chosen in the picker with the models
and efforts of omp, Pi and Claude Code; the commands of each step, written in the skill at every
save; the missing-skill warning; self-review protection across harnesses and providers.
See «Harnesses» and «Commands in the skill» in `HANDOFF.md`.

**Done in Metis (pull request #793, 2026-12-27):** agents read the binding from the frozen
policy and move to the step's backup when a quota error stops it (`resolve-model.py` is gone);
no more `jq`; the two links in `.claude/skills`; «Steps in Claude Code» in the factory skill,
where such a step is a `claude -p` job of the task orchestrator.

**Done in Metis (2026-12-29):** Pi takes the place of Claude Code. The task orchestrator and the hard
review run on Opus 5.6 in Pi, the hard builder on Sonnet 5.6 in Pi, and the researcher has a backup
there; the other steps stay in omp. The factory skill has its «Commands», and `AGENTS.md` and
`.omp/RULES.md` follow the new rule. No step is a hidden `claude -p` job any more. Rehearsed on a toy
repository; see «Commands in the skill» in `HANDOFF.md`.

**First real run (2026-12-29 and 30):** the owner had trusted `~/Dev/metis-worktrees` in Pi. The task
orchestrator ran in Pi for all four tasks and finished them; research, builders and reviews ran in
visible omp tabs. No backup was used: when the reviewer's quota ran out, that task waited for it to
reset.

**Left:** a task of hard complexity. Only the hard review runs in Pi, and all four tasks were medium.

**Acceptance:** a real Metis task completes a review run by Pi.

### Before the repository becomes public

Decided on 2026-12-27: it stays private and as it is for now; clean everything then.

- `HANDOFF.md` and `PLAN.md` hold local paths and Metis details, and are in the Git history
  from the first commit: move them out and publish with a new history.
- Add `README.md` and a `LICENSE` that the owner chooses.
- Until then there are no tags or releases and the version stays 0.1.0: finished work is merged to
  `main` through a pull request. The first public release is 0.1.0; then add a release step to
  `panoptes-dev` (version, notes, the owner's yes, tag on the merge commit, `gh release create`).

### Trial — Tern's browser for prototype work

Can start: Metis task 173a is merged. On a copy of the prototype. No Panoptes code: if it
works, it becomes a rule in Metis's prototype skill.

- `tern browser` opens a page off screen (`"show":false`), then `snapshot`, `act`,
  `eval` and `capture` drive it; `pick` lets the owner click an element for the agent.
- Linux needs `wpewebkit` (installed on 2026-12-26).
- First use: let the reviewer see the changed states. The Chromium suite stays the
  check that decides, because it relies on Chromium's virtual time, and PR screenshots
  stay on Chromium so they remain comparable.

### To explore — Gherkin specs

Raised by the owner on 2026-12-26. Step 1 is written in the Metis factory skill («Scenarios»,
checked by `check-pr.py --scenarios`) and had its first run on 2026-12-29 and 30.

| Task | Review rounds | Research, build and review | Cases the scenarios had missed |
|---|---|---|---|
| 173a, no scenarios | 6 | about $5 after four rounds | — |
| 203a | 2 | $7.13 | 3 |
| 204a | 1 | $6.24 | none; the reviewer added one, already covered |
| 202a | 2 | $10.96 | 2 |
| 205a | 2 | $11.20 | 2 |

Fewer rounds, but the tasks differ in size and models, so this does not prove that the scenarios
are the reason. The blocking findings were mostly checks that could not fail, which a scenario
does not prevent. **Proposal:** leave step 2 out. `check-pr.py` already enforces the scenarios where
they are used, and nothing in the run asked for a setting in Panoptes. The owner decides.

1. **Task specs, no Panoptes code.** On one real task, the research step writes the
   acceptance checks as Given/When/Then scenarios with stable IDs in the frozen
   contract. The builder names the test for each scenario, the reviewer checks each one,
   and a script reports scenarios without a test. Use Gherkin as a format, not a
   Cucumber runner: step definitions would be a second layer to maintain.
2. **If that finds real gaps:** a step setting in Panoptes that says a step writes or
   must satisfy the spec, with a check that some step writes it before others need it.

Open questions: who approves the scenarios when the owner is away, and whether a
different model should write them than the one that builds. Keep visual quality,
performance and concurrency out of the scenarios; other checks cover them better.

### To explore — Design a workflow from its specs

The owner likes this one (2026-12-26): write how the workflow must behave as Gherkin
scenarios, create the graph from them, and keep them as its tests. Nothing decided yet.

1. **Check first.** A small fixed set of sentences (complexity, result, step, limit, end)
   and a checker that walks the graph, starts no agent and needs no AI. A sentence it
   does not know is an error, never a guess. Try it on the Code Factory graph.
2. **Then create.** From the scenarios Carly proposes the graph with the existing typed
   operations. The checker runs every scenario on the draft before the owner applies it.
   The checker, not Carly, says whether the graph satisfies the specs.
3. **Show what the specs leave open:** links no scenario covers, and outcomes no
   scenario describes. Panoptes asks; it does not invent them silently.

Step 1 is useful without step 2. Scenarios would live in a second block of the same
`SKILL.md`, so they are saved, reviewed and frozen with the graph. A failing scenario
should block a save, like an invalid graph. Models, efforts and instructions stay out of
the sentences, except rules such as "the reviewer is not an author".

## Verification

Use focused model/parser tests and native Tern headless scenarios (`tern shot` or
`tern serve` with `plugins load` in a scratch profile). Verify real clicks, saved
bytes, reload, and visual output; do not pass a mock UI in place of the plugin.
Keep scenarios deterministic and offline except for the explicitly authorized live
Carly check. Do not install tools, link a live plugin, create a remote, or publish
anything to verify P1.
