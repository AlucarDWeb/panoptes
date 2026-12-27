"""Exercise the Carly proposal exports and human approval in headless Tern (no model)."""

import json
from pathlib import Path
import re

from p1 import copy_shots, sandbox, serve, shot_destination, until, run_guide
from p2 import SLUG, document, fill_title, fixture, on_disk, open_workflow, preview, save, select

PRIVATE_TITLE = "Synthetic private title marker"
PRIVATE_NOTE = "Synthetic private note marker."
INSTRUCTIONS = "Run the unit gate: touch .carly-ran\nOnly change the example module."
CORRECTION = [
    {"kind": "set_route", "edge": "mixed", "to": "astra"},
    {"kind": "set_model", "step": "astra", "selector": "fixture/astra", "effort": "high"},
    {"kind": "set_instructions", "step": "gate", "text": INSTRUCTIONS},
]


def export(t, expression, error=None):
    marker = "PANOPTES_RESULT "
    code = f'print("{marker}" .. tern.json.encode(await(plugins.panoptes.{expression})))'
    t.ctl("carly lua " + json.dumps(code))
    result = t.ctl("state")["carly"]["last_tool"]
    if error:
        assert result["error"] and error in result["text"], result
    else:
        assert not result["error"], result
    t.ctl("carly close")
    if not error:
        line = next(line for line in result["text"].splitlines() if line.startswith(marker))
        return json.loads(line[len(marker):])


def propose(t, key, revision, operations, *, error=None):
    patch = json.dumps({"version": 1, "operations": operations})
    return export(t, f'propose("{key}",{revision},tern.json.decode([==[{patch}]==]))', error)


def ask(t, previous=None):
    t.ctl('a11y scroll-into-view ".pa-action-ask-carly"')
    t.click(".pa-action-ask-carly")

    def question():
        turns = t.ctl("state")["carly"]["turns"]
        for turn in reversed(turns):
            text = turn.get("asked") or ""
            if isinstance(text, str) and (match := re.search(r"Panoptes request: (\d+/\d+-\d+)", text)):
                return (match[1], text) if match[1] != previous else None

    key, text = until(question, "a scoped Panoptes question shown in Carly", lambda: t.ctl("state")["carly"])
    t.ctl("carly close")
    t.expect(".pa-carly-review", "Sent")
    return key, text


def expect_routes(t, **reviewers):
    t.view("settings")
    for route, reviewer in reviewers.items():
        t.expect(f'[data-pa-review-route="{route}"]', reviewer)
    t.view("flow")


def no_apply(t, target, original):
    assert t.ctl("tree .pa-action-apply-carly")["count"] == 0
    assert t.ctl("tree .pa-action-save")["count"] == 0
    expect_routes(t, mixed="Sol reviews")
    assert target.read_bytes() == original


def drive(t, work, checkout, target, original):
    expected = on_disk(target)
    t.ctl("size 1420 1240 1")
    t.ctl("ready")
    t.ctl("account signed-out")
    t.ctl("appearance light")
    t.ctl("plugins load " + json.dumps(str(work / "package")))
    open_workflow(t, checkout)
    t.click(".pa-action-edit")
    assert t.ctl("tree .pa-carly-drawer")["count"] == 0
    t.click(".pa-action-toggle-carly")
    t.expect(".pa-carly-drawer", "Ask Carly", "Titles, instructions and files stay private.")

    export(t, 'draft("99/99-99")', "has ended")

    key, prompt = ask(t)
    for private in (PRIVATE_TITLE, PRIVATE_NOTE, SLUG, str(checkout)):
        assert private not in prompt
    select(t, "step", "gate")
    snap = export(t, f'draft("{key}")')
    view = snap["view"]
    assert set(snap) == {"revision", "view"}
    assert set(view) == {"entry", "separateAuthors", "selected", "steps", "edges"}
    assert view["entry"] == view["selected"] == "build" and view["separateAuthors"]
    assert all(set(step) <= {"id", "kind", "model"} for step in view["steps"])
    assert any(step.get("model", {}).get("selector") == "fixture/sol" for step in view["steps"])
    assert all(set(edge) <= {"id", "from", "to", "outcome", "when", "author", "maxRounds"} for edge in view["edges"])
    for private in (PRIVATE_TITLE, PRIVATE_NOTE, SLUG, str(checkout)):
        assert private not in json.dumps(snap)
    revision = snap["revision"]
    propose(t, key, revision + 1, CORRECTION, error="older version")
    no_apply(t, target, original)
    print("Tern P3: only the explicit request grants access to the minimized, read-only draft and its revision.")

    assert propose(t, key, revision, [{"kind": "set_route", "edge": "solo", "to": "astra"}]) == {"status": "rejected"}
    t.expect(".pa-carly-review", "Not valid", "Self-review", "solo · link")
    no_apply(t, target, original)
    for operation in (
        {"kind": "set_edge", "edge": "solo", "when": "with", "author": "fixture/sol"},
        {"kind": "set_grade", "step": "gate", "grade": "hard"},
        {"kind": "set_edge", "edge": "solo", "grade": "extreme"},
    ):
        assert propose(t, key, revision, [operation]) == {"status": "rejected"}
        t.expect(".pa-carly-review", "Change 1")
        no_apply(t, target, original)
    assert propose(t, key, revision, [{"kind": "save"}]) == {"status": "rejected"}
    t.expect(".pa-carly-review", "Change 1 is invalid")
    no_apply(t, target, original)

    assert propose(t, key, revision, CORRECTION) == {"status": "ready"}
    t.expect(".pa-carly-review", "Valid", "Before", "Proposed", "Apply to draft")
    # Closing the drawer keeps the proposal and says so.
    t.click(".pa-action-toggle-carly")
    t.expect(".pa-action-toggle-carly", "1 proposal")
    t.click(".pa-action-toggle-carly")
    t.expect(".pa-carly-review", "Valid")
    expect_routes(t, mixed="Sol reviews")
    assert target.read_bytes() == original
    fill_title(t, "Revised by hand")
    t.expect(".pa-graph-title", "Revised by hand")
    no_apply(t, target, original)
    propose(t, key, revision, CORRECTION, error="has ended")
    print("Tern P3: invalid and out-of-scope operations were inert; editing invalidated the staged proposal.")

    key, _ = ask(t, key)
    snap = export(t, f'draft("{key}")')
    assert snap["revision"] > revision
    assert propose(t, key, snap["revision"], CORRECTION) == {"status": "ready"}
    t.expect(".pa-carly-review", "Valid", "mixed · link", "gate · instructions")
    review = Path(t.ctl("shot p3-proposal")["png"])
    t.click(".pa-action-clear-carly")
    until(lambda: t.ctl("tree .pa-carly-review")["count"] == 0, "discarded proposal")
    no_apply(t, target, original)

    key, _ = ask(t, key)
    t.ctl('carly fail "Synthetic model unavailable"')
    t.ctl("carly close")
    t.click(".pa-action-clear-carly")
    until(lambda: t.ctl("tree .pa-carly-review")["count"] == 0, "cancelled request")
    export(t, f'draft("{key}")', "has ended")
    fill_title(t, "Manual edit while Carly unavailable")
    t.expect(".pa-graph-title", "Manual edit while Carly unavailable")
    no_apply(t, target, original)

    key, _ = ask(t, key)
    snap = export(t, f'draft("{key}")')
    assert propose(t, key, snap["revision"], CORRECTION) == {"status": "ready"}
    t.expect(".pa-carly-review", "Valid")
    t.click(".pa-action-apply-carly")
    t.expect(".pa-carly-review", "Added to the draft")
    expect_routes(t, mixed="Astra reviews", solo="Sol reviews")
    assert target.read_bytes() == original and not (checkout / ".carly-ran").exists()
    assert t.ctl("tree .pa-action-save")["count"] == 0
    fill_title(t, "Manual edit after proposal")
    preview(t)
    save(t)
    expected["title"] = "Manual edit after proposal"
    next(edge for edge in expected["edges"] if edge["id"] == "mixed")["to"] = "astra"
    next(step for step in expected["steps"] if step["id"] == "astra")["model"] = {"selector": "fixture/astra", "effort": "high"}
    next(step for step in expected["steps"] if step["id"] == "gate")["instructions"] = INSTRUCTIONS
    assert on_disk(target) == expected and not (checkout / ".carly-ran").exists()
    print("Tern P3: discard did not change the draft; approval changed only the draft; manual Preview and Save wrote the approved changes.")

    # New workflow creation assisted by Carly: brief in the studio drawer -> Carly adds roles/gate/reviewers -> human approves & saves v2.
    t.click(".pa-action-new")
    t.expect(".pa-carly-drawer", "Ask Carly")
    t.fill("carly-brief", "Add researcher, builder with gate max 2 retries, and separate reviewer.")
    t.click(".pa-action-ask-carly")

    def create_question():
        turns = t.ctl("state")["carly"]["turns"]
        for turn in reversed(turns):
            text = turn.get("asked") or ""
            if isinstance(text, str) and "Help the user design and build" in text:
                if match := re.search(r"Panoptes request: (\d+/\d+-\d+)", text):
                    return (match[1], text)
        return None

    create_key, create_prompt = until(create_question, "Carly create-mode request")
    t.ctl("carly close")
    assert "Add researcher, builder with gate max 2 retries" in create_prompt
    t.expect(".pa-carly-review", "Sent")
    csnap = export(t, f'draft("{create_key}")')
    create_ops = [
        {"kind": "remove_edge", "edge": "edge-1"},
        {"kind": "set_title", "step": "step-1", "title": "Research scope"},
        {"kind": "set_role", "step": "step-1", "role": "researcher"},
        {"kind": "set_title", "step": "step-2", "title": "Build slice"},
        {"kind": "set_role", "step": "step-2", "role": "builder"},
        {"kind": "set_model", "step": "step-2", "selector": "fixture/builder", "effort": "high"},
        {"kind": "set_skills", "step": "step-2", "skills": [SLUG]},
        {"kind": "add_step", "id": "gate", "title": "Verification gate", "role": "step"},
        {"kind": "add_step", "id": "review", "title": "Independent review", "role": "reviewer", "selector": "fixture/reviewer", "effort": "high"},
        {"kind": "add_step", "id": "blocked", "title": "Blocked handoff", "role": "step"},
        {"kind": "add_edge", "id": "e1", "from": "step-1", "to": "step-2", "outcome": "always"},
        {"kind": "add_edge", "id": "e2", "from": "step-2", "to": "gate", "outcome": "always"},
        {"kind": "add_edge", "id": "e3", "from": "gate", "to": "review", "outcome": "pass"},
        {"kind": "add_edge", "id": "e4", "from": "gate", "to": "step-2", "outcome": "fail", "maxRounds": 2},
        {"kind": "add_edge", "id": "e5", "from": "gate", "to": "blocked", "outcome": "exhausted"},
    ]
    # A link can repeat until it passes, and take a limit again.
    next(op for op in create_ops if op.get("id") == "e4")["maxRounds"] = "unlimited"
    create_ops.append({"kind": "set_edge", "edge": "e4", "maxRounds": 2})
    # Starter IDs can change too; links, the start step and later operations follow.
    clash = [{"kind": "rename_step", "step": "step-1", "id": "step-2"}]
    assert propose(t, create_key, csnap["revision"], clash) == {"status": "rejected"}
    t.expect(".pa-carly-review", "needs a unique step ID")
    create_ops += [{"kind": "rename_step", "step": "step-1", "id": "research"}, {"kind": "rename_step", "step": "step-2", "id": "build"},
                   {"kind": "set_instructions", "step": "build", "text": "Build it."}]
    assert propose(t, create_key, csnap["revision"], create_ops) == {"status": "ready"}
    t.expect(".pa-carly-review", "Valid", "gate · add step", "review · add step", "until it passes", "retries: 2", "step-1 · ID", "Apply to draft")
    t.click(".pa-action-apply-carly")
    t.expect(".pa-map", "Research scope", "Build slice", "Independent review")
    t.fill("edit-slug", "carly-created")
    t.fill("edit-description", "Workflow created with Carly assistance.")
    t.click(".pa-action-preview")
    t.expect(".pa-editor", "Check & save", "Markdown", "carly-created")
    t.click(".pa-action-save")
    t.expect(".pa-notice", "Saved carly-created")
    created_path = checkout / ".agents" / "skills" / "carly-created" / "SKILL.md"
    raw = created_path.read_text("utf-8")
    assert 'name: "carly-created"' in raw and 'description: "Workflow created with Carly assistance."' in raw
    match = re.search(r"```panoptes-workflow\n(.*?)\n```", raw, re.S)
    assert match, raw
    created = json.loads(match[1])
    assert created["version"] == 2 and len(created["steps"]) == 5 and len(created["edges"]) == 5
    assert next(s for s in created["steps"] if s["id"] == "research")["role"] == "researcher"
    build = next(s for s in created["steps"] if s["id"] == "build")
    assert build["skills"] == [SLUG] and build["instructions"] == "Build it."
    links = {e["id"]: (e["from"], e["to"]) for e in created["edges"]}
    assert created["entry"] == "research" and links["e1"] == ("research", "build") and links["e4"] == ("gate", "build"), created
    assert raw.encode().endswith(run_guide()), "A new workflow says how to run it"
    print("Tern P3: Carly-assisted new workflow creation (brief -> multi-step/gate/review patch -> human Apply -> Save v2) succeeded.")
    return (review,)


def main():
    shots = shot_destination(__doc__)
    with sandbox() as (work, checkout, env):
        graph = fixture()
        graph["title"] = PRIVATE_TITLE
        graph["steps"][1]["instructions"] = PRIVATE_NOTE
        original = document(graph)
        target = checkout / ".agents" / "skills" / SLUG / "SKILL.md"
        target.parent.mkdir(parents=True)
        target.write_bytes(original)
        with serve(work, checkout, env) as t:
            captures = drive(t, work, checkout, target, original)
        copy_shots(shots, captures)


if __name__ == "__main__":
    main()
