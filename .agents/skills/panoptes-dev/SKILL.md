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

<!-- panoptes:commands: Panoptes rewrites this part at every save. Change the steps, not this text. -->
## Commands

How to start each step that has a `model`. If other text in this file says otherwise, follow this part.

| Step | Harness | Command |
|---|---|---|
| `orchestrator` | Claude Code | `env ANTHROPIC_MODEL=claude-opus-5-6 claude --permission-mode auto --effort high` |
| `builder` | Claude Code | `env ANTHROPIC_MODEL=claude-sonnet-5-6 claude --permission-mode auto --effort high` |
| `gate` | omp | `omp --model opencode-go/deepseek-v4.1-flash:high` |
| `reviewer` | Claude Code | `env ANTHROPIC_MODEL=claude-opus-5-6 claude --permission-mode dontAsk --allowedTools Read,Grep,Glob,Write --effort medium` |
| `handoff` | omp | `omp --model opencode-go/deepseek-v4.1-flash:high` |

**Subagent or tab.** Compare the step's harness with the one you are running in yourself, which your
system prompt names.

- The same one: start the step as a subagent, with your own tool, on the model in its command.
- Another one: open the step in a Tern tab with its command, where the user can follow it.
- Claude Code: always a Tern tab, even from Claude Code, whose subagents can't take an exact model.
- A step that starts other steps itself: always a Tern tab, because a subagent may not be able to.

Say which of the two you use before each step. Never start a step as a hidden process, with `-p` or `&`:
the user can't see it there.

**Subagent in omp.** Use your `task` tool.

- `model`: all that follows `--model` in the command, effort included, such as `opencode-go/deepseek-v4.1-flash:high`.
  The result names the model that ran: check it. omp accepts only the models that it is set up for, so
  if it refuses this one, use a Tern tab.
- `name`: the step's ID. `agent`: `reviewer` for a `kind: review` step, otherwise leave it out.
- When a link returns to the step, do not start another subagent: write to `agent://<name>`.

**Tern tab.** Write the step's brief to a file outside the repository. End it with: "Write your whole
report to REPORT, then stop." Reviewers can't run commands in a tab, so put the diff in their brief.
Then replace the words in capitals and run these from the folder where the step has to work:

```bash
# Once for each run: your Tern session, then a folder for the briefs and reports
tern inspect --json | python3 -c 'import json, os, sys; print(*[s["id"] for s in json.load(sys.stdin)["sessions"] for t in s["tabs"] for b in t["blocks"] if str(b["id"]) == os.environ.get("TERN_PANE")])'
mktemp -d

# Open the step. It prints the number of its block. Without a session number, leave SESSION out
tern new tab SESSION --json --cwd "$PWD" --keep-open -- COMMAND "Read BRIEF and follow it."
tern rename BLOCK STEP

# Wait for the step. This can take five minutes: give the command that long, and repeat it if it is cut off
for i in 1 2 3 4 5 6; do
  tern agents wait BLOCK --timeout 240 >/dev/null || { [ $? = 124 ] && echo "still working"; break; }
  [ -s REPORT ] && { echo "done"; break; }
  echo "no report yet"; sleep 5
done

# When a link returns to the step, use its tab again, with a new brief and a new report file. Then wait
tern send BLOCK paste "Read BRIEF and follow it." && tern send BLOCK keys enter
```

- `done`: read the report.
- `still working`: wait again. After half an hour, see with `tern capture BLOCK --surfaces` if it still
  moves.
- Only `no report yet`, or an error: read the tab with `tern capture BLOCK --surfaces`. It shows what
  went wrong, such as a refused login or a spent quota.
- A question in the tab, such as whether to trust the folder, is for the user, and Tern shows it to
  them. Never answer it yourself: wait again.
- Once no link can lead back to the step, close its tab with `tern close BLOCK`.
<!-- /panoptes:commands -->

## How to run it

**Roles.** Each step has one owner, and nobody does the work of another step.

| Who | What they do |
|---|---|
| Runner: you | Start the steps, pass on results, choose the links. Do only the steps without a `model`. |
| A step with a `model` | A new agent on exactly that `selector`, `effort` and `harness` (omp if there is none). |
| `kind: author` (Builder) | The only one who writes code. |
| `kind: review` (Reviewer) | Only reads. Gives a pass or fail with its findings. |
| `kind: task` | What its `instructions` say. It leaves the code as it is, unless they say otherwise. |

Before the first step, note what `git status` already shows: those changes are the user's, so keep
them out of commits and pull requests. Then show the user this plan, with one row for each step:

| Step | Who does it | Model and effort |
|---|---|---|

Write "subagent" or "Tern tab" for each step with a `model`, as «Commands» above says, and "runner"
for the others. Then follow the plan.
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
- If a step may not change the code, say so in the brief too. Afterwards check with `git status` that
  it changed nothing, also after a review.
- When a link returns to a step, continue with the same agent.
- With `separateAuthors`, a model never reviews code that it wrote, not even as a backup. It is the
  same model in every harness and from every provider.
- `skills` are instructions to read, in `.agents/skills/<name>/SKILL.md`, before the step.

**Starting an agent.** «Commands», above, says how to start each step that has a `model`, how to wait
for it and how to continue it. Panoptes writes that part from the steps at every save.

**When a model can't run.** If its quota is spent, run the step on the `backup` in its `model`;
it is the same round. If there is no backup, or for any other reason, stop and tell the user.
Never choose another model yourself.

**Merging.** Merge a pull request only with `autoMerge: true`, after the review and every check
passed on its latest commit. Otherwise never merge.

At the end, report the result, the steps and models that ran, the retries used and what is
still open.
