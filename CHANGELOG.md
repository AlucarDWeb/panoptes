# Changelog

## Unreleased

### Added

- New workflows can start from a template: Feature, Bug fix, By complexity or Research. Pick one under
  «Start from», choose the models, then save. Switching keeps the title, short name and description you typed.
- New workflows say who does each step. The agent you start is only the runner: every step with a model goes
  to a new agent on that model, and the runner shows this plan before it starts. Workflows saved before keep
  their old text.

### Fixed

- In new workflows, only a review runs without commands. Steps that reproduce or check something can run
  them, and each step's report goes to a file so that it cannot get lost.
- Saving a skill in the folder that Tern loads Panoptes from no longer closes the workflow. After any reload
  Panoptes comes back to the same place, with an unsaved draft still there. A Carly proposal must be asked again.
- Flowchart cards show the model and effort in full. Long names continue on the next line and the card
  grows with them, also when the step ID is long.
- The exported SVG shows the same full text.
