-- What an agent needs to run any workflow. New files get it below their workflow block, where people can edit it.
return [==[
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
- With `maxReviewRounds`, every review step in the run shares one limit. Once it is reached, a
  failed review goes straight to `reviewExhaustedTo`: no extra builder or reviewer runs.
- Links with a `grade` go by the complexity of the work: `easy`, `medium` or `hard`. If there is
  no link for it, take the next one up. Once set by a graded link or a builder, the complexity
  never goes down, and a builder with a `grade` raises it to at least that one.

**Steps.** Follow the step's `instructions` and give it the results of the earlier steps.

- In the brief, tell the agent its step and role, and that it does only that step.
- If a step may not change the code, say so in the brief too. Afterwards check with `git status` that
  it changed nothing, also after a review.
- When a link returns to a step, continue with the same agent.
- With `separateAuthors`, a model never reviews code that it wrote, not even as a backup: a
  builder's backup counts as an author, and a reviewer's backup counts as a reviewer. It is the
  same model in every harness and from every provider.
- With `separateFamilies`, a reviewer from the same model family (for example two Claude models)
  as any builder on the path is blocked.
- `skills` are instructions to read, in `.agents/skills/<name>/SKILL.md`, before the step.

**Starting an agent.** «Commands», above, says how to start each step that has a `model`, how to wait
for it and how to continue it. Panoptes writes that part from the steps at every save.

**When a model can't run.** If its quota is spent, run the step on the `backup` in its `model`;
it is the same round. If there is no backup, or for any other reason, stop and tell the user.
Never choose another model yourself.

**Exits.** An end step may be marked `exit: approved`, `exit: open` or `exit: blocked`. Only an
`approved` exit allows merging, and only after a review passed following the last code change;
`open` and `blocked` exits never allow merging.

**Parallel groups.** Start a group only through its entry step: start every branch, each writing only
its own `output` folder and staying inside its `writeScope`, and serialize steps on `exclusive` resources.
Wait for all branches, ignore duplicate deliveries, and deliver each branch once in the declared order.
If a required branch fails, is cancelled or is missing, never approve synthesis: take `onIncompleteTo`
when set, otherwise stop with an incomplete join. The join and every later step see all authors and
families from every branch, the highest complexity, and one shared review-round budget.

**Merging.** Merge a pull request only with `autoMerge: true`, after the review and every check
passed on its latest commit. Static checks never replace verifying the actual HEAD commit before
merging. Otherwise never merge.

At the end, report the result, the steps and models that ran, the retries used and what is
still open.

**Experiments.** Experiment manifests are exported separately from workflow files. Deterministic checks run
before any optional independent judge, pairwise order is swapped and inversions count as ties, and external
execution requires separate authorization in isolated environments.
]==]
