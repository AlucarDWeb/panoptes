---
name: "fix-bug"
description: "Reproduces a bug, fixes it with a test, checks and reviews it, and opens a pull request."
---

## Invocation

Invoke this skill by name (`fix-bug`) and provide the workflow input.
The workflow definition below describes the steps, roles, skills and links.

**You are the runner.** You start the steps and pass on their results. A step with a `model` is
never yours: start a new agent on that model, even for the first step and even if you run on the
same model. Before that, do not investigate, edit or review anything yourself. You do only the
steps without a `model`. Read «How to run it» below the definition before you start.

```panoptes-workflow
{
  "edges": [
    {
      "from": "reproduce",
      "id": "reproduce-fix",
      "outcome": "always",
      "to": "fix"
    },
    {
      "from": "fix",
      "id": "fix-check",
      "outcome": "always",
      "to": "check"
    },
    {
      "from": "check",
      "id": "check-pass",
      "outcome": "pass",
      "to": "review"
    },
    {
      "from": "check",
      "id": "check-fail",
      "maxRounds": 2,
      "outcome": "fail",
      "to": "fix"
    },
    {
      "from": "check",
      "id": "check-exhausted",
      "outcome": "exhausted",
      "to": "handoff"
    },
    {
      "from": "review",
      "id": "review-pass",
      "outcome": "pass",
      "to": "pull-request"
    },
    {
      "from": "review",
      "id": "review-fail",
      "maxRounds": 2,
      "outcome": "fail",
      "to": "fix"
    },
    {
      "from": "review",
      "id": "review-exhausted",
      "outcome": "exhausted",
      "to": "handoff"
    }
  ],
  "entry": "reproduce",
  "separateAuthors": true,
  "steps": [
    {
      "id": "reproduce",
      "instructions": "Reproduce the bug and find its cause. Report the exact steps, the expected and actual results, and the files involved. If it cannot be reproduced, stop and ask the user. Do not edit the code.",
      "kind": "task",
      "model": {
        "effort": "high",
        "selector": "opencode-go/deepseek-v4.1-flash"
      },
      "role": "scout",
      "title": "Reproduce"
    },
    {
      "id": "fix",
      "instructions": "Add a test that fails because of the bug, then fix the cause with the smallest change. Report the test failing before the fix and passing after it.",
      "kind": "author",
      "model": {
        "effort": "high",
        "selector": "opencode-go/deepseek-v4.1-flash"
      },
      "title": "Fix"
    },
    {
      "id": "check",
      "instructions": "Run the tests and checks that the repository documents. For a visible change, look at the real screens too. Report pass or fail with the evidence, and give the builder concrete findings on a failure. Do not edit the code.",
      "kind": "task",
      "model": {
        "effort": "high",
        "harness": "claude-code",
        "selector": "anthropic/claude-sonnet-5-6"
      },
      "role": "auditor",
      "title": "Check"
    },
    {
      "id": "review",
      "instructions": "Read-only review of the diff. Give a verdict on each acceptance check with file:line evidence. Block only for defects in the agreed scope, and list the rest as notes.",
      "kind": "review",
      "model": {
        "effort": "high",
        "harness": "claude-code",
        "selector": "anthropic/claude-opus-5-6"
      },
      "title": "Review"
    },
    {
      "id": "pull-request",
      "instructions": "Check the diff for secrets and personal data. Create a branch from the main branch, commit, push it and open a pull request with what changes, the acceptance checks, the test and review results, and the known limits. Never push to the main branch. Give the user the link.",
      "kind": "task",
      "title": "Pull request"
    },
    {
      "id": "handoff",
      "instructions": "The work did not pass. Report what was done, why it stopped and what is still open. Leave the changes uncommitted and do not open a pull request.",
      "kind": "task",
      "title": "Hand-off"
    }
  ],
  "title": "Fix a bug",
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
