"""Exercise steps that run in Claude Code, with a stand-in for its command line."""

import json
from pathlib import Path

from p1 import copy_shots, sandbox, serve, shot_destination, until
from p2 import edge, preview, save, select, step
from p3 import ask, export, propose

SLUG = "synthetic-mixed-harness"
OPUS, SONNET = "anthropic/claude-opus-5-6", "anthropic/claude-sonnet-5-6"
OMP_OPUS = "stencil/anthropic/claude-opus-5.6"
LEVELS = ["low", "medium", "high"]
OMP = {"models": [
    {"provider": "stencil", "selector": OMP_OPUS, "name": "Opus through omp", "thinking": LEVELS},
    # The same selector as a Claude Code model: only the harness tells them apart.
    {"provider": "anthropic", "selector": SONNET, "name": "Sonnet through omp", "thinking": LEVELS},
    {"provider": "other", "selector": "other/spare", "name": "Spare Model", "thinking": LEVELS},
]}
CLAUDE = [
    {"value": "default", "resolvedModel": "claude-opus-5-6", "displayName": "Default (recommended)"},
    {"value": "opus", "resolvedModel": "claude-opus-5-6", "displayName": "Opus 5.6", "supportedEffortLevels": LEVELS},
    {"value": "sonnet", "resolvedModel": "claude-sonnet-5-6", "displayName": "Sonnet 5.6", "supportedEffortLevels": LEVELS},
    {"value": "not a model; rm -rf"},
]


def graph():
    return {
        "version": 2, "title": "Mixed harness", "entry": "build", "separateAuthors": True,
        "steps": [step("build", "Build", "author", "builder"),
                  {**step("review", "Review", "review", "sol"), "skills": ["linked", "unlinked"]}],
        "edges": [edge("build-review", "build", "review")],
    }


def script(path, body):
    path.parent.mkdir(exist_ok=True)
    path.write_text("#!/bin/sh\n" + body, "utf-8")
    path.chmod(0o755)


def stand_ins(work, checkout):
    script(work / "omp", f"cat <<'EOF'\n{json.dumps(OMP)}\nEOF\n")
    storage = work / "package" / "storage.py"
    source = storage.read_text("utf-8")
    assert source.count('["omp", "models", "--json"]') == 1
    storage.write_text(source.replace('"omp", "models"', f'{json.dumps(str(work / "omp"))}, "models"'), "utf-8")
    reply = {"type": "control_response", "response": {"subtype": "success", "request_id": "models", "response": {"models": CLAUDE}}}
    # Record what was asked: a prompt here would spend the user's tokens.
    script(work / "claude-bin" / "claude", f"cat > {work}/asked\necho '{{\"type\":\"system\"}}'\ncat <<'EOF'\n{json.dumps(reply)}\nEOF\n")
    for name in ("linked", "unlinked"):
        skill = checkout / ".agents" / "skills" / name / "SKILL.md"
        skill.parent.mkdir(parents=True)
        skill.write_text(f"---\nname: {name}\n---\n", "utf-8")
    links = checkout / ".claude" / "skills"
    links.mkdir(parents=True)
    (links / "linked").symlink_to("../../.agents/skills/linked")


def stored(target):
    block = target.read_text("utf-8").split("```panoptes-workflow\n", 1)[1].split("\n```", 1)[0]
    return json.loads(block)


def option(selector, harness):
    return f'[data-pa-model-option="{selector}"][data-pa-harness="{harness}"]'


def pick(t, picker, selector, harness):
    t.click(picker)
    t.expect(option(selector, harness))
    t.ctl("a11y scroll-into-view " + json.dumps(option(selector, harness)))
    t.click(option(selector, harness))


def drive(t, work, checkout, target):
    t.ctl("size 1440 1100 1")
    t.ctl("ready")
    t.ctl("account signed-out")
    t.ctl("appearance dark")
    t.ctl("plugins load " + json.dumps(str(work / "package")))
    t.ctl("plugins run plugin.panoptes.open")
    t.fill("path", checkout)
    t.click(".pa-action-choose")
    t.open_skill(SLUG)
    t.expect(".pa-editor", "Saved", "Mixed harness")
    t.click('[data-pa-step="review"]')
    t.click(".pa-inspector .pa-action-edit")

    # The list names both harnesses; one with the same selector stays a separate choice.
    t.click("#pa-model")
    t.expect(".pa-model-drawer", "Claude Code", "Opus 5.6", "Sonnet 5.6", "Sonnet through omp", "Spare Model")
    assert t.ctl('tree [data-pa-harness="claude-code"]')["count"] == 2, "Default and malformed entries are left out"
    t.click(option(OPUS, "claude-code"))
    t.expect("#pa-model", "Opus 5.6", "Claude Code", OPUS)
    t.click('.pa-inspector [data-pa-effort-level="high"]')
    t.expect(".pa-claude-missing", "can't find unlinked.", ".agents/skills/unlinked")
    t.expect('[data-pa-step="review"]', "Claude Code · opus-5-6 · high")
    asked = json.loads((work / "asked").read_text("utf-8"))
    assert asked["type"] == "control_request" and asked["request"] == {"subtype": "initialize"}, asked

    # The author may not be the same Claude model through omp, whatever its provider and spelling.
    select(t, "step", "build")
    assert t.ctl("tree .pa-claude-missing")["count"] == 0
    pick(t, "#pa-model", OMP_OPUS, "omp")
    t.expect("#pa-model", "Opus through omp")
    assert t.ctl("tree #pa-model .pa-harness")["count"] == 0
    t.click(".pa-action-preview")
    t.expect(".pa-error", "Self-review", OPUS, OMP_OPUS)
    pick(t, "#pa-model", SONNET, "claude-code")
    t.expect("#pa-model", "Sonnet 5.6", "Claude Code")
    pick(t, "#pa-model", SONNET, "omp")
    t.expect("#pa-model", "Sonnet through omp")
    assert t.ctl("tree #pa-model .pa-harness")["count"] == 0, "Picking omp's model leaves Claude Code"
    pick(t, "#pa-model", SONNET, "claude-code")
    # A typed selector belongs to omp.
    t.click("#pa-model")
    t.click(".pa-action-custom-model")
    t.fill("selector", "fixture/builder")
    t.expect("#pa-model", "fixture/builder")
    until(lambda: t.ctl("tree #pa-model .pa-harness")["count"] == 0, "a typed model leaves Claude Code")
    t.click("#pa-model")

    # A backup on the other harness, from the Models view.
    t.view("models")
    row, backup = '[data-pa-role-step="review"]', '[data-pa-model-picker="role:review/backup"]'
    pick(t, backup, "other/spare", "omp")
    t.click(f'{row} .pa-models-backup [data-pa-effort-level="low"]')
    t.expect(row, "Opus 5.6", "Claude Code", "Spare Model")
    shots = [Path(t.ctl("shot claude-models")["png"])]
    t.view("flow")
    select(t, "step", "review")
    shots.append(Path(t.ctl("shot claude-flow")["png"]))
    print("Tern Claude Code: its models sit beside omp's; missing skills are named; self-review is caught across harnesses.")

    # Carly: an effort change keeps the harness; Claude Code refuses other models.
    t.click(".pa-action-toggle-carly")
    t.expect(".pa-action-ask-carly")
    key, _ = ask(t)
    snap = export(t, f'draft("{key}")')
    assert snap["view"]["steps"][1]["model"] == {"selector": OPUS, "effort": "high", "harness": "claude-code"}, snap
    wrong = {"kind": "set_model", "step": "review", "selector": "other/spare", "effort": "high", "harness": "claude-code"}
    assert propose(t, key, snap["revision"], [wrong]) == {"status": "rejected"}
    t.expect(".pa-carly-review", "Claude Code can't run other/spare")
    change = {"kind": "set_model", "step": "review", "selector": OPUS, "effort": "medium"}
    assert propose(t, key, snap["revision"], [change]) == {"status": "ready"}
    t.expect(".pa-carly-review", "medium · Claude Code")
    t.click(".pa-action-apply-carly")
    t.click(".pa-action-toggle-carly")

    preview(t)
    save(t, SLUG)
    expected = graph()
    expected["steps"][0]["model"] = {"selector": "fixture/builder", "effort": "medium"}
    expected["steps"][1]["model"] = {"selector": OPUS, "effort": "medium", "harness": "claude-code",
                                     "backup": {"selector": "other/spare", "effort": "low"}}
    assert stored(target) == expected, stored(target)
    t.view("models")
    t.expect(row, "Opus 5.6", "Claude Code", "Backup: other/spare · low")
    print("Tern Claude Code: main and backup on different harnesses round-trip; Carly keeps the harness.")

    # Without Claude Code's list, omp's still works and the reason is shown.
    script(work / "claude-bin" / "claude", "exit 1\n")
    t.view("flow")
    t.click('[data-pa-step="review"]')
    t.click(".pa-inspector .pa-action-edit")
    t.click("#pa-model")
    t.click(".pa-model-refresh")
    t.expect(".pa-model-drawer", "Claude Code did not list its models.", "Spare Model")
    t.expect("#pa-model", "claude-opus-5-6", "Claude Code")
    print("Tern Claude Code: a failed model list leaves omp's in place and says why.")
    return shots


def main():
    shots = shot_destination(__doc__)
    with sandbox() as (work, checkout, env):
        stand_ins(work, checkout)
        target = checkout / ".agents" / "skills" / SLUG / "SKILL.md"
        target.parent.mkdir(parents=True)
        target.write_text(f"---\nname: {SLUG}\n---\n\n```panoptes-workflow\n{json.dumps(graph())}\n```\n", "utf-8")
        with serve(work, checkout, env) as t:
            captures = drive(t, work, checkout, target)
        copy_shots(shots, captures)


if __name__ == "__main__":
    main()
