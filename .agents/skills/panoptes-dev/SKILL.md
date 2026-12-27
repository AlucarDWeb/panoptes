---
name: "panoptes-dev"
description: "Dev workflow for panoptes"
---

## Invocation

Invoke this skill by name (`panoptes-dev`) and provide the workflow input.
The workflow definition below describes the steps, roles, skills and links.

**You are the runner.** You start the steps and pass on their results. A step with a `model` is
never yours: start a new agent on that model, even for the first step and even if you run on the
same model. Before that, do not investigate, edit or review anything yourself. You do only the
steps without a `model`. Read «How to run it» below the definition before you start.

```panoptes-workflow
{
  "autoMerge": true,
  "edges": [
    {
      "from": "orchestrator",
      "id": "orchestrator-builder",
      "outcome": "always",
      "to": "builder"
    },
    {
      "from": "builder",
      "id": "builder-gate",
      "outcome": "always",
      "to": "gate"
    },
    {
      "from": "gate",
      "id": "gate-pass",
      "outcome": "pass",
      "to": "reviewer"
    },
    {
      "from": "gate",
      "id": "gate-fail",
      "maxRounds": 2,
      "outcome": "fail",
      "to": "builder"
    },
    {
      "from": "gate",
      "id": "gate-exhausted",
      "outcome": "exhausted",
      "to": "handoff"
    },
    {
      "from": "reviewer",
      "id": "review-pass",
      "outcome": "pass",
      "to": "pull-request"
    },
    {
      "from": "reviewer",
      "id": "review-fail",
      "maxRounds": 2,
      "outcome": "fail",
      "to": "builder"
    },
    {
      "from": "reviewer",
      "id": "review-exhausted",
      "outcome": "exhausted",
      "to": "handoff"
    }
  ],
  "entry": "orchestrator",
  "separateAuthors": true,
  "steps": [
    {
      "id": "orchestrator",
      "instructions": "Read HANDOFF.md and PLAN.md. Define the next single task: scope, non-goals, and Gherkin scenarios. Do not exceed that scope.",
      "kind": "task",
      "model": {
        "effort": "high",
        "harness": "claude-code",
        "selector": "anthropic/claude-opus-5-6"
      },
      "role": "orchestrator",
      "title": "Orchestrator"
    },
    {
      "id": "builder",
      "instructions": "Implement only the scope from Orchestrator. Add one test for each Gherkin scenario. Keep the storage.py guards intact. Do not make changes outside the agreed scope.",
      "kind": "author",
      "model": {
        "effort": "high",
        "harness": "claude-code",
        "selector": "anthropic/claude-sonnet-5-6"
      },
      "title": "Builder"
    },
    {
      "id": "gate",
      "instructions": "Run every test suite under tests/, at most 3 at once. Inspect real Tern screenshots. Report pass/fail with evidence. On failure, give concrete findings for the Builder.",
      "kind": "task",
      "model": {
        "effort": "high",
        "selector": "opencode-go/deepseek-v4.1-flash"
      },
      "role": "auditor",
      "title": "Gate"
    },
    {
      "id": "reviewer",
      "instructions": "Read-only review. Give a verdict for each Gherkin scenario with file:line evidence. On failure, give concrete findings for the Builder.",
      "kind": "review",
      "model": {
        "effort": "medium",
        "harness": "claude-code",
        "selector": "anthropic/claude-opus-5-6"
      },
      "title": "Reviewer"
    },
    {
      "id": "pull-request",
      "instructions": "Only after the review passed. Do it yourself: it needs the user's answers.\n1. Update HANDOFF.md and PLAN.md with results, decisions and open points.\n2. Add what changes for the person who uses Panoptes to «Unreleased» in CHANGELOG.md. Leave the version in plugin.toml alone.\n3. Run the P1 suite again. If any code changed after the review, stop: it needs the gate and the review again.\n4. Check for secrets and personal data. Create a branch from main, commit, push the branch and open a pull request to main with gh pr create: what changes, the scenarios, the test and review results, and the known limits. Never commit or push on main directly.\n5. Give the user the link and stop. The user merges, unless the workflow has autoMerge: true. If the code changes in the pull request, it needs the gate and the review again.\nNo tags or releases while the repository is private. Never change its visibility or force-push. Ask before reloading the plugin.",
      "kind": "task",
      "title": "Pull request"
    },
    {
      "id": "handoff",
      "instructions": "The task did not pass. Update HANDOFF.md and PLAN.md with what was done, why it stopped and the open points, and return a short report for the user. Never commit, open a pull request or reload the plugin.",
      "kind": "task",
      "model": {
        "effort": "high",
        "selector": "opencode-go/deepseek-v4.1-flash"
      },
      "title": "Hand-off"
    }
  ],
  "title": "panoptes-dev",
  "version": 2
}
```

## How to run it

**Roles.** Each step has one owner, and nobody does the work of another step.

| Who | What they do |
|---|---|
| Runner: you | Start the steps, pass on results, choose the links. Do only the steps without a `model`. |
| A step with a `model` | A new agent on exactly that `selector`, `effort` and `harness`. |
| `kind: author` (Builder) | The only one who writes code. |
| `kind: review` (Reviewer) | Only reads. Gives a pass or fail with its findings. |
| `kind: task` | What its `instructions` say. It leaves the code as it is, unless they say otherwise. |

Before the first step, note what `git status` already shows: those changes are the user's, so keep
them out of commits and pull requests. Then show the user this plan, with one row for each step:

| Step | Who does it | Model and effort |
|---|---|---|

Write "new agent" for each step with a `model` and "runner" for the others, then follow the plan.
Do one step at a time, starting at `entry`, with the user's request as the input. Before each step,
say which one starts and on which model. If you did a step that was not yours, say so and give it to
its owner.

**Links.** After a step, take the link whose `outcome` matches its result: `pass` or `fail`
when the step has them, otherwise `always`. A step without links ends the workflow.

- `maxRounds` on a `fail` link is how many times you may take it in the whole run. With 2, the
  first two failures go back; the third takes the `exhausted` link. `unlimited` goes back until
  the step passes.
- Links with a `grade` go by the complexity of the work: `easy`, `medium` or `hard`. If there is
  no link for it, take the next one up. The complexity never goes down, and a builder with a
  `grade` raises it to at least that one.

**Steps.** Follow the step's `instructions` and give it the results of the earlier steps.

- In the brief, tell the agent its step and role, and that it does only that step.
- After a review, check with `git status` that it changed nothing.
- When a link returns to a step, resume the same agent.
- With `separateAuthors`, a model never reviews code that it wrote, not even as a backup. A
  Claude model is the same one in omp and in Claude Code.
- `skills` are instructions to read, in `.agents/skills/<name>/SKILL.md`, before the step.

**Starting an agent.** Use these commands, not a subagent tool of your own, which may run another
model. Write the brief in a temporary file outside the repository, then run it from
the repository folder. `$id` is a new lowercase UUID; keep it to resume. `$out` is a new file next
to the brief for each run: it holds the step's report.

```bash
# No harness: omp
omp -p --model "$selector" --thinking "$effort" --session-id "$id" "@$brief" </dev/null >"$out" 2>"$out.err"
# "harness": "claude-code". $model is the selector without "anthropic/"
claude -p --model "$model" --effort "$effort" --session-id "$id" --output-format json <"$brief" >"$out" 2>"$out.err"
```

- To resume, use `--resume="$id"` instead of `--session-id`, with the new brief.
- Only a `kind: review` step runs without commands: add `--no-tools --tools read,grep,glob` in omp,
  or `--permission-mode dontAsk --allowedTools "Read,Grep,Glob"` in Claude Code, and put the diff in
  the brief.
- Every other step must be able to run commands, also when it may not edit the code: it has to
  reproduce, test or measure. In Claude Code add `--permission-mode auto`. If it may not edit, say so
  in the brief and check with `git status` afterwards.
- A step prints nothing until it ends, often for many minutes. That is normal: wait for it, and do not
  read its streams. Then read the whole report in `$out` (in Claude Code's JSON, the `result` field)
  and give it to the next step.
- A nonzero exit, or `is_error` in Claude Code's JSON, means that the step did not finish.
- Set a time limit that suits the step. If it passes, stop that process, check what it left with
  `git status`, and resume it once; if it hangs again, stop and tell the user.

**When a model can't run.** If its quota is spent, run the step on the `backup` in its `model`;
it is the same round. If there is no backup, or for any other reason, stop and tell the user.
Never choose another model yourself.

**Merging.** Merge a pull request only with `autoMerge: true`, after the review and every check
passed on its latest commit. Otherwise never merge.

At the end, report the result, the steps and models that ran, the retries used and what is
still open.
