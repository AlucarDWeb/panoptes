"""Starting points for a new workflow, in headless Tern."""

import json
from pathlib import Path

from claude import stored
from p1 import copy_shots, run_guide, sandbox, serve, shot_destination, until
from p2 import select, set_model

# Each template: steps, links, and the steps that need a model before saving.
TEMPLATES = {
    "feature": ("build-feature", 6, 8, ["build", "review"]),
    "bug-fix": ("fix-bug", 6, 8, ["fix", "review"]),
    "by-complexity": ("build-by-complexity", 9, 17, ["easy-build", "medium-build", "hard-build", "review", "hard-review"]),
    "research": ("research-question", 4, 3, []),
}


def choose(t, id_):
    t.click(f'[data-pa-template="{id_}"]')
    until(lambda: t.ctl(f'tree [data-pa-template="{id_}"][aria-pressed="true"]')["count"] == 1, f"template {id_}")


def gone(t, selector):
    until(lambda: t.ctl("tree " + selector)["count"] == 0, f"no {selector}")


def drive(t, work, checkout):
    t.ctl("size 1440 1100 1")
    t.ctl("ready")
    t.ctl("account signed-out")
    t.ctl("appearance dark")
    t.ctl("plugins load " + json.dumps(str(work / "package")))
    t.ctl("plugins run plugin.panoptes.open")
    t.fill("path", checkout)
    t.click(".pa-action-choose")
    t.click(".pa-action-new")
    t.expect(".pa-template-strip", "Start from", "Blank", "Feature", "Bug fix", "By complexity", "Research", "Two empty steps.")

    # Switching replaces the steps and the suggested details, never what was typed.
    choose(t, "feature")
    t.expect(".pa-map", "Plan", "Build", "Check", "Review", "Pull request", "Hand-off", "6 steps · 8 links")
    t.expect(".pa-template-strip", "then a pull request", "Choose 2 models")
    assert (t.value("edit-slug"), t.value("workflow-title")) == ("build-feature", "Build a feature")
    captures = [Path(t.ctl("shot template-feature")["png"])]
    choose(t, "research")
    assert (t.value("edit-slug"), t.value("workflow-title")) == ("research-question", "Research a question")
    t.fill("edit-slug", "mine")
    t.fill("workflow-title", "My title")
    choose(t, "bug-fix")
    assert (t.value("edit-slug"), t.value("workflow-title")) == ("mine", "My title")
    assert t.value("edit-description").startswith("Reproduces a bug")
    choose(t, "blank")
    t.expect(".pa-map", "Prepare", "2 steps · 1 link")
    assert (t.value("edit-slug"), t.value("edit-description")) == ("mine", "")

    # Looking at a step keeps the choice open; the first edit closes it, so a switch cannot discard work.
    choose(t, "feature")
    select(t, "step", "review")
    t.expect(".pa-template-strip", "Feature")
    t.fill("step-title", "My review")
    gone(t, ".pa-template-strip")
    t.expect(".pa-map", "My review", "6 steps · 8 links")
    t.click(".pa-action-preview")
    t.expect(".pa-error", "Add a model (provider/model) and effort for Build.")
    t.click(".pa-action-cancel-edit")
    print("Tern templates: switching keeps typed details; the first edit locks the choice; missing models are named.")

    # Every template saves once its builders and reviewers have models.
    for id_, (slug, steps, links, needs) in TEMPLATES.items():
        t.click(".pa-action-new")
        choose(t, id_)
        t.expect(".pa-map", f"{steps} steps · {links} links")
        if id_ == "by-complexity":
            captures.append(Path(t.ctl("shot template-by-complexity")["png"]))
        for step in needs:
            select(t, "step", step)
            set_model(t, "fixture/" + step)
            t.fill("effort", "high")
        t.click(".pa-action-preview")
        t.expect(".pa-editor", "Check & save")
        t.click(".pa-action-save")
        t.expect(".pa-notice", "Saved " + slug)
        target = checkout / ".agents" / "skills" / slug / "SKILL.md"
        graph = stored(target)
        assert (len(graph["steps"]), len(graph["edges"])) == (steps, links), graph
        assert graph["separateAuthors"] and "autoMerge" not in graph
        assert {s["id"]: s["model"] for s in graph["steps"] if "model" in s} == {
            step: {"selector": "fixture/" + step, "effort": "high"} for step in needs}
        assert all(s["instructions"] for s in graph["steps"])
        assert target.read_bytes().endswith(run_guide())
    print("Tern templates: all four save as valid workflows with only the chosen models.")

    t.ctl("size 610 980 1")
    t.ctl("appearance light")
    t.click(".pa-action-new")
    choose(t, "feature")
    captures.append(Path(t.ctl("shot template-narrow")["png"]))
    return captures


def main():
    shots = shot_destination(__doc__)
    with sandbox() as (work, checkout, env):
        with serve(work, checkout, env) as t:
            captures = drive(t, work, checkout)
        copy_shots(shots, captures)


if __name__ == "__main__":
    main()
