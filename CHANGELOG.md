# Changelog

## Unreleased

### Added

- Every step can run in omp, Pi or Claude Code. The model picker opens with one tab for each: choose the
  harness, then one of its models. A backup can use another one. Pi's models and efforts come from Pi itself.
- Panoptes writes the commands in the skill. At every save, the part «Commands» gets the exact command of
  each step and says how to start it: as a subagent when the agent that starts it runs in the same harness,
  in a visible Tern tab when it runs in another. It also says how to wait for a step and how to continue it.
  The rest of the file stays yours.
- New workflows can start from a template: Feature, Bug fix, By complexity or Research. Pick one under
  «Start from», choose the models, then save. Switching keeps the title, short name and description you typed.
- New workflows say who does each step. The agent you start is only the runner: every step with a model goes
  to a new agent on that model, and the runner shows this plan before it starts. Workflows saved before keep
  their old text.

### Changed

- Self-review protection now knows a model by its name under any provider, not only Claude models. A
  workflow in which one model writes and reviews the same code through two providers can no longer be saved.
  Dated versions of a model count as the same model.

### Fixed

- Panoptes opens on a busy computer. When other programs kept the processor occupied, the tab could show
  «UI initialization exceeded 50ms» instead of the page. A workflow may say «Loading…» for a moment.
- Two kinds of workflow no longer break the page: one where only links with a retry limit lead to a step that
  repeats, and one from an older file with a long rule on a model.
- In new workflows, only a review runs without commands. Steps that reproduce or check something can run
  them.
- Saving a skill in the folder that Tern loads Panoptes from no longer closes the workflow. After any reload
  Panoptes comes back to the same place, with an unsaved draft still there. A Carly proposal must be asked again.
- Flowchart cards show the model and effort in full. Long names continue on the next line and the card
  grows with them, also when the step ID is long.
- The exported SVG shows the same full text.
