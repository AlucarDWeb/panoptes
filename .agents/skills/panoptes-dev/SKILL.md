---
name: "panoptes-dev"
description: "Dev workflow for panoptes"
---

## Invocation

Invoke this skill by name (`panoptes-dev`) and provide the workflow input.
The workflow definition below describes the steps, roles, skills and links.

```panoptes-workflow
{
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
      "to": "release"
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
      "id": "release",
      "instructions": "Only after the review passed. Do it yourself: it needs the user's answers.\n1. Update HANDOFF.md and PLAN.md with results, decisions and open points.\n2. Choose the next version by SemVer from the last v* tag: a fix is a patch, a new feature is a minor, a change that breaks saved workflows is a major (a minor while below 1.0). Set it in plugin.toml and add it to CHANGELOG.md (create it if missing) with what changes for the person who uses Panoptes.\n3. If the version is the only thing that changed after the review, run the P1 suite again; if any code changed, stop: it needs the gate and the review again.\n4. Check for secrets and personal data. Create a branch from main, commit, push the branch and open a pull request to main with gh pr create: what changes, the scenarios, the test and review results, and the known limits. Never commit or push on main directly.\n5. Give the user the link and stop. The user merges, unless the workflow has autoMerge: true. If the code changes in the pull request, it needs the gate and the review again.\n6. After the merge, show the version and the notes and ask one question: publish this release? After a clear yes, tag v<version> on the merge commit on main, push the tag, and run gh release create with the same notes. Check that the release is online and points at that commit.\nNever change the repository's visibility, force-push, move an existing tag, or replace a published release. If the repository is public and has no LICENSE or README.md, do not publish: tell the user. Ask before reloading the plugin.",
      "kind": "task",
      "title": "Release"
    },
    {
      "id": "handoff",
      "instructions": "The task did not pass. Update HANDOFF.md and PLAN.md with what was done, why it stopped and the open points, and return a short report for the user. Never commit, release or reload the plugin.",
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

The agent that reads this runs the workflow. Do one step at a time, starting at `entry`, and
follow the user's request as the input. Keep a short log: step, model, result, link taken.

**Links.** After a step, take the link whose `outcome` matches its result: `pass` or `fail`
when the step has them, otherwise `always`. A step without links ends the workflow.

- `maxRounds` on a `fail` link is how many times you may take it in the whole run. With 2, the
  first two failures go back; the third takes the `exhausted` link. `unlimited` goes back until
  the step passes.
- Links with a `grade` go by the complexity of the work: `easy`, `medium` or `hard`. If there is
  no link for it, take the next one up. The complexity never goes down, and a builder with a
  `grade` raises it to at least that one.

**Steps.** Follow the step's `instructions` and give it the results of the earlier steps.

- `kind: author` writes the code. `kind: review` only reads: it gives a pass or fail with its
  findings. Check with `git status` that it changed nothing.
- A step without a `model` is yours. So is the entry step when you already run on its model.
  Every other step goes to a new agent on exactly that `selector` and `effort`; when a link
  returns to it, resume the same agent.
- With `separateAuthors`, a model never reviews code that it wrote, not even as a backup. A
  Claude model is the same one in omp and in Claude Code.
- `skills` are instructions to read, in `.agents/skills/<name>/SKILL.md`, before the step.

**Running a step.** Write its brief in a temporary file outside the repository, then run it from
the repository folder. `$id` is a new lowercase UUID; keep it to resume.

```bash
# No harness: omp
omp -p --model "$selector" --thinking "$effort" --session-id "$id" "@$brief" </dev/null
# "harness": "claude-code". $model is the selector without "anthropic/"
claude -p --model "$model" --effort "$effort" --session-id "$id" --output-format json <"$brief"
```

- To resume, use `--resume="$id"` instead of `--session-id`, with the new brief.
- For a step that only reads, add `--no-tools --tools read,grep,glob` in omp, or
  `--permission-mode dontAsk --allowedTools "Read,Grep,Glob"` in Claude Code, and put the
  diff in the brief. A Claude Code step that writes needs `--permission-mode auto`.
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
