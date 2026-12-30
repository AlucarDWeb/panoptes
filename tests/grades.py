"""Decisions by complexity instead of by model, and renaming step and link IDs, in headless Tern."""

import copy
import json
from pathlib import Path

from p1 import copy_shots, sandbox, serve, shot_destination, until
from p2 import SLUG, document, fixture, menu_choice, on_disk, open_workflow, preview, save, select, select_edge, set_model


def policy():
    """A slice rating, two builders with an escalation, and a review that still depends on a model."""
    graph = fixture()
    graph["steps"][5]["model"]["selector"] = "fixture/astra"
    next(e for e in graph["edges"] if e["id"] == "mixed")["to"] = "astra"
    return graph


def by_id(graph):
    return {item["id"]: item for item in graph["steps"] + graph["edges"]}


def blocked(t, target, before, *needles):
    t.click(".pa-action-preview")
    t.expect(".pa-error", *needles)
    assert t.ctl("tree .pa-action-save")["count"] == 0 and target.read_bytes() == before


def rename(t, old, new):
    t.fill("node-id", new)
    t.click(".pa-action-rename-id")
    t.expect(".pa-inspector .pa-id", new)
    assert old == new or t.ctl(f'tree [data-pa-step="{old}"]')["count"] == 0


def drive(t, work, checkout, target):
    t.ctl("size 1440 1100 1")
    t.ctl("ready")
    t.ctl("account signed-out")
    t.ctl("appearance dark")
    t.ctl("plugins load " + json.dumps(str(work / "package")))
    open_workflow(t, checkout)
    original = target.read_bytes()

    # An older file keeps its model rule until someone replaces it, and it converts in one click.
    t.click(".pa-action-edit")
    select_edge(t, "route", "mixed")
    t.expect(".pa-inspector", "With fixture/sol", "depends on a specific model")
    old_rule = Path(t.ctl("shot grades-old-rule")["png"])
    t.click(".pa-action-use-grades")
    t.expect("#pa-grade", "Hard")
    assert t.ctl("tree .pa-model-rule")["count"] == 0
    t.view("settings")
    t.expect('[data-pa-review-route="mixed"]', "Hard complexity", "Astra reviews")
    t.expect('[data-pa-review-route="solo"]', "Medium complexity", "Sol reviews")
    t.view("flow")

    # The rule survives another model, title and ID on the hard builder.
    select(t, "step", "takeover")
    t.expect("#pa-step-grade", "Hard")
    set_model(t, "fixture/neon")
    t.fill("step-title", "Neon builds hard slices")
    t.fill("node-id", "route")
    t.click(".pa-action-rename-id")
    t.expect(".pa-error", "already uses the ID route")
    t.fill("node-id", "Not Valid")
    blocked(t, target, original, "lowercase letters, digits and dashes")
    t.click('[data-pa-step="build"]')
    t.expect(".pa-error", "lowercase letters, digits and dashes")
    t.expect(".pa-inspector .pa-id", "takeover")
    t.fill("node-id", "takeover")
    t.click(".pa-action-id-from-title")
    t.expect(".pa-inspector .pa-id", "neon-builds-hard-slices")
    rename(t, "neon-builds-hard-slices", "hard-author")
    t.fill("node-id", "enter-author")
    t.ctl('a11y focus "#pa-node-id"')
    t.ctl("key Enter")
    t.expect(".pa-inspector .pa-id", "enter-author")
    # A typed ID also applies when another item is selected, and on Review & save.
    t.fill("node-id", "hard-builder")
    select(t, "step", "build")
    t.expect('[data-pa-step="hard-builder"]', "Neon builds hard slices")
    select_edge(t, "route", "mixed")
    t.fill("node-id", "hard-review")
    renamed = Path(t.ctl("shot grades-link")["png"])
    preview(t)
    save(t)
    expected = policy()
    items = by_id(expected)
    items["takeover"].update(id="hard-builder", title="Neon builds hard slices", grade="hard",
                             model={"selector": "fixture/neon", "effort": "medium"})
    items["build"]["grade"] = "medium"
    for link in expected["edges"]:
        for end in ("from", "to"):
            link[end] = "hard-builder" if link[end] == "takeover" else link[end]
    for id_, grade in (("mixed", "hard"), ("solo", "medium")):
        items[id_].pop("when"), items[id_].pop("author")
        items[id_]["grade"] = grade
    items["mixed"]["id"] = "hard-review"
    assert on_disk(target) == expected, on_disk(target)
    t.expect(".pa-map", "Neon builds hard slices")
    print("Tern grades: a model rule converted to complexity; a new model, title and ID on the builder left the review decision alone.")

    # Without a grade on the takeover, a medium slice it took over would go back to the same reviewer.
    saved = target.read_bytes()
    t.click(".pa-action-edit")
    select(t, "step", "hard-builder")
    set_model(t, "fixture/sol")
    menu_choice(t, "step-grade", "Not set")
    blocked(t, target, saved, "Self-review", "medium complexity")
    menu_choice(t, "step-grade", "Hard")
    # Nothing leads to a medium review once every builder works on hard slices.
    select(t, "step", "build")
    menu_choice(t, "step-grade", "Hard")
    blocked(t, target, saved, "Sol reviews can't be reached", "no path from the start meets")
    menu_choice(t, "step-grade", "Medium")
    # A role that writes no code has no complexity.
    menu_choice(t, "role", "Scout")
    until(lambda: t.ctl("tree #pa-step-grade")["count"] == 0, "no complexity outside builders")
    t.click(".pa-action-cancel-edit")
    t.expect(".pa-editor", "Saved")
    assert target.read_bytes() == saved

    # Build a decision by hand: a second link pairs up with the first one.
    t.click(".pa-action-edit")
    select(t, "step", "build")
    t.click(".pa-action-add-edge")
    menu_choice(t, "destination", "Neon builds hard slices")
    blocked(t, target, saved, "one link for each complexity")
    menu_choice(t, "grade", "Hard")
    t.expect("#pa-grade", "Hard")
    select_edge(t, "build", "build-gate")
    t.expect("#pa-grade", "Medium")
    # This builder only ever does medium work, so its hard link is dead but harmless.
    preview(t)
    save(t)
    links = by_id(on_disk(target))
    assert links["build-gate"]["grade"] == "medium"
    assert {k: v for k, v in links["edge-1"].items() if k != "id"} == {
        "from": "build", "to": "hard-builder", "outcome": "always", "grade": "hard"}
    # Easy joins the same decision: its own link, and until then easy work follows Medium.
    saved = target.read_bytes()
    t.click(".pa-action-edit")
    select(t, "step", "build")
    menu_choice(t, "step-grade", "Easy")
    preview(t)
    t.click(".pa-action-back")
    select(t, "step", "route")
    t.click(".pa-action-add-next-step")
    t.fill("step-title", "Quick check")
    t.click(".pa-action-id-from-title")
    t.expect(".pa-inspector .pa-id", "quick-check")
    menu_choice(t, "role", "Reviewer")
    set_model(t, "fixture/quick")
    t.fill("effort", "low")
    select(t, "step", "route")
    t.click('.pa-link-row[title*="edge-"]')
    menu_choice(t, "grade", "Easy")
    t.expect(".pa-inspector", "follows the next one up")
    three = Path(t.ctl("shot grades-three")["png"])
    # Sol only reviews medium work, and no builder leaves any now.
    blocked(t, target, saved, "Sol reviews can't be reached", "no path from the start meets")
    select(t, "step", "build")
    menu_choice(t, "step-grade", "Not set")
    preview(t)
    save(t)
    review = {e["grade"]: e["to"] for e in on_disk(target)["edges"] if e["from"] == "route"}
    assert review == {"easy": "quick-check", "medium": "sol", "hard": "astra"}, review
    # Taking another link's complexity swaps the two instead of repeating it.
    saved = target.read_bytes()
    t.click(".pa-action-edit")
    select_edge(t, "route", "solo")
    menu_choice(t, "grade", "Easy")
    t.view("settings")
    t.expect('[data-pa-review-route="solo"]', "Easy complexity", "Sol reviews")
    t.expect(".pa-review-routing", "Medium complexity", "Quick check")
    t.click(".pa-action-cancel-edit")
    t.expect(".pa-editor", "Saved")
    assert target.read_bytes() == saved
    # Hard work is never sent down to a lower complexity.
    t.click(".pa-action-edit")
    t.view("flow")
    select_edge(t, "route", "hard-review")
    t.click(".pa-action-remove-node")
    select(t, "step", "astra")
    t.click(".pa-action-remove-node")
    blocked(t, target, saved, "From Review routing, add a link for hard complexity")
    print("Tern grades: easy, medium and hard share a decision; a missing complexity moves up, never down.")
    print("Tern grades: takeovers without a complexity are caught as self-review; hand-made decisions pair Medium with Hard.")
    return old_rule, renamed, three


def main():
    shots = shot_destination(__doc__)
    with sandbox() as (work, checkout, env):
        target = checkout / ".agents" / "skills" / SLUG / "SKILL.md"
        target.parent.mkdir(parents=True)
        target.write_bytes(document(copy.deepcopy(policy())))
        with serve(work, checkout, env) as t:
            captures = drive(t, work, checkout, target)
        copy_shots(shots, captures)


if __name__ == "__main__":
    main()
