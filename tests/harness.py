"""Choose the harness of a step: omp, Pi or Claude Code, with stand-ins for their command lines."""

import json
from pathlib import Path

from p1 import copy_shots, sandbox, serve, shot_destination, until
from p2 import edge, preview, save, select, step
from p3 import ask, export, propose

SLUG = "synthetic-mixed-harness"
OPUS, SONNET = "anthropic/claude-opus-5-6", "anthropic/claude-sonnet-5-6"
OMP_OPUS = "stencil/anthropic/claude-opus-5.6"
SPARE, DEEP = "other/spare", "zeta/vendor/deep"
LEVELS = ["low", "medium", "high"]
OMP = {"models": [
    {"provider": "stencil", "selector": OMP_OPUS, "name": "Opus through omp", "thinking": LEVELS},
    # The same selector as a Claude Code model: only the harness tells them apart.
    {"provider": "anthropic", "selector": SONNET, "name": "Sonnet through omp", "thinking": LEVELS},
    {"provider": "other", "selector": SPARE, "name": "Spare Model", "thinking": LEVELS},
]}
# Pi has some of omp's models too, and one of its providers alone can list hundreds.
PI = [
    {"provider": "other", "id": "spare", "name": "Spare through Pi", "reasoning": True},
    {"provider": "zeta", "id": "vendor/deep", "name": "Deep", "reasoning": True,
     "thinkingLevelMap": {"off": None, "minimal": None, "medium": None, "max": "max"}},
    {"provider": "zeta", "id": "plain", "name": "Plain", "reasoning": False},
    *({"provider": "router", "id": f"many/model-{n:03}", "name": f"Many {n:03}", "reasoning": False} for n in range(300)),
]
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


def answers(path, asked, reply):
    """A program that writes down what it was asked, prints a line of its own and then the reply."""
    script(path, f"(echo \"$*\"; cat) > {asked}\necho '{{\"type\":\"system\"}}'\ncat <<'EOF'\n{json.dumps(reply)}\nEOF\n")


def stand_ins(work, checkout):
    script(work / "omp", f"cat <<'EOF'\n{json.dumps(OMP)}\nEOF\n")
    storage = work / "package" / "storage.py"
    source = storage.read_text("utf-8")
    assert source.count('["omp", "models", "--json"]') == 1
    storage.write_text(source.replace('"omp", "models"', f'{json.dumps(str(work / "omp"))}, "models"'), "utf-8")
    answers(work / "bin" / "claude", work / "asked-claude", {
        "type": "control_response",
        "response": {"subtype": "success", "request_id": "models", "response": {"models": CLAUDE}},
    })
    answers(work / "bin" / "pi", work / "asked-pi", {
        "type": "response", "command": "get_available_models", "success": True, "data": {"models": PI},
    })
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


def harness_tab(t, harness):
    t.click(f'[data-pa-harness-tab="{harness}"]')
    until(lambda: t.ctl(f'tree [data-pa-harness-tab="{harness}"][aria-selected="true"]')["count"] == 1, f"{harness} tab")


def pick(t, picker, selector, harness):
    t.click(picker)
    harness_tab(t, harness)
    t.expect(option(selector, harness))
    t.ctl("a11y scroll-into-view " + json.dumps(option(selector, harness)))
    t.click(option(selector, harness))
    gone(t, ".pa-model-drawer")


def gone(t, selector):
    until(lambda: t.ctl("tree " + selector)["count"] == 0, f"no {selector}")


def type_model(t, harness, selector):
    t.click("#pa-model")
    harness_tab(t, harness)
    if t.ctl("tree .pa-action-custom-model")["count"]:
        t.click(".pa-action-custom-model")
    t.fill("selector", selector)
    t.expect("#pa-model", selector)
    # The edit also removes the error bar, and the page moves up: a click sent before that hits what is beside its target.
    gone(t, ".pa-error")
    t.click("#pa-model")
    gone(t, ".pa-model-drawer")


def shown(t):
    return {id_: t.ctl(f'tree [data-pa-model-option][data-pa-harness="{id_}"]')["count"] for id_ in ("omp", "pi", "claude-code")}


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

    # First the harness, then its own models. Pi's long list is cut, and the filter finds the rest.
    t.click("#pa-model")
    t.expect(".pa-model-drawer", "Runs as a subagent when omp starts the step", "Sonnet through omp", "Spare Model")
    assert shown(t) == {"omp": 3, "pi": 0, "claude-code": 0}, shown(t)
    harness_tab(t, "pi")
    t.expect(".pa-model-drawer", "Runs as a subagent when Pi starts the step", "Spare through Pi", "Many 049", "250 more")
    assert shown(t) == {"omp": 0, "pi": 53, "claude-code": 0}, shown(t)
    t.fill("model-search", "many/model-287")
    t.expect(option("router/many/model-287", "pi"))
    shots = [Path(t.ctl("shot harness-picker")["png"])]
    harness_tab(t, "claude-code")
    t.expect(".pa-model-drawer", "No matching models")
    t.fill("model-search", "")
    t.expect(".pa-model-drawer", "Always runs in a Tern tab.", "Opus 5.6", "Sonnet 5.6")
    assert shown(t) == {"omp": 0, "pi": 0, "claude-code": 2}, "Default and malformed entries are left out"
    t.click(option(OPUS, "claude-code"))
    t.expect("#pa-model", "Opus 5.6", "Claude Code", OPUS)
    t.click('.pa-inspector [data-pa-effort-level="high"]')
    t.expect(".pa-claude-missing", "can't find unlinked.", ".agents/skills/unlinked")
    t.expect('[data-pa-step="review"]', "Claude Code · opus-5-6 · high")
    asked = (work / "asked-claude").read_text("utf-8").split("\n", 1)[1]
    assert json.loads(asked)["request"] == {"subtype": "initialize"}, asked
    asked = (work / "asked-pi").read_text("utf-8").splitlines()
    assert asked == ["--mode rpc --no-session", '{"type":"get_available_models"}'], asked
    print("Tern harness: each one shows its own models, without sending a prompt; missing skills are named for Claude Code.")

    # The author may not be the same model from another provider or harness, whatever its spelling.
    select(t, "step", "build")
    assert t.ctl("tree .pa-claude-missing")["count"] == 0
    pick(t, "#pa-model", OMP_OPUS, "omp")
    t.expect("#pa-model .pa-harness", "omp")
    t.click(".pa-action-preview")
    t.expect(".pa-error", "Self-review", OPUS, OMP_OPUS)
    pick(t, "#pa-model", SONNET, "claude-code")
    t.expect("#pa-model", "Sonnet 5.6", "Claude Code")
    pick(t, "#pa-model", SONNET, "omp")
    t.expect("#pa-model", "Sonnet through omp")
    t.expect("#pa-model .pa-harness", "omp")

    # The efforts are the ones Pi offers for the model.
    pick(t, "#pa-model", DEEP, "pi")
    t.expect("#pa-model", "Deep", "Pi", DEEP)
    t.click('.pa-inspector [data-pa-effort-level="max"]')
    efforts = [node["text"] for node in t.ctl("tree .pa-inspector [data-pa-effort-level]")["nodes"]]
    assert efforts == ["low", "high", "max"], efforts
    t.expect('[data-pa-step="build"]', "Pi · deep · max")

    # A typed model belongs to the open tab. Looking at another one changes nothing.
    t.click("#pa-model")
    t.expect('[data-pa-harness-tab="pi"][aria-selected="true"]', "Pi")
    harness_tab(t, "omp")
    t.click(".pa-action-custom-model")
    t.expect(".pa-model-drawer", "Custom selector (runs in omp)")
    assert t.value("selector") == ""
    t.expect("#pa-model", DEEP)
    t.click("#pa-model")
    type_model(t, "claude-code", "other/typed")
    t.click(".pa-action-preview")
    t.expect(".pa-error", "Claude Code can't run other/typed")
    type_model(t, "omp", "other/typed")
    t.expect("#pa-model .pa-harness", "omp")
    for version in ("", "-2026-12-14", "-12-2026", "-12-14", "-1214"):
        same = f"openrouter/vendor/claude-opus-5.6{version}:free"
        type_model(t, "pi", same)
        t.click(".pa-action-preview")
        t.expect(".pa-error", "Self-review", OPUS, same)
    type_model(t, "pi", "ollama/deep:70b")
    print("Tern harness: a typed model runs where it was typed; self-review is caught across harnesses and providers.")

    # A backup starts on the harness of its step, and can use another one.
    t.view("models")
    row, backup = '[data-pa-role-step="review"]', '[data-pa-model-picker="role:review/backup"]'
    t.click(backup)
    t.expect('[data-pa-harness-tab="claude-code"][aria-selected="true"]', "Claude Code")
    t.click(backup)
    pick(t, backup, SPARE, "pi")
    t.click(f'{row} .pa-models-backup [data-pa-effort-level="low"]')
    t.expect(row, "Opus 5.6", "Claude Code", "Spare through Pi", "Pi")
    shots.append(Path(t.ctl("shot harness-models")["png"]))
    t.view("flow")
    select(t, "step", "review")
    shots.append(Path(t.ctl("shot harness-flow")["png"]))

    # Carly: an effort change keeps the harness; Claude Code refuses other models.
    t.click(".pa-action-toggle-carly")
    t.expect(".pa-action-ask-carly")
    key, _ = ask(t)
    snap = export(t, f'draft("{key}")')
    assert snap["view"]["steps"][1]["model"] == {"selector": OPUS, "effort": "high", "harness": "claude-code"}, snap
    wrong = {"kind": "set_model", "step": "review", "selector": SPARE, "effort": "high", "harness": "claude-code"}
    assert propose(t, key, snap["revision"], [wrong]) == {"status": "rejected"}
    t.expect(".pa-carly-review", "Claude Code can't run other/spare")
    changes = [{"kind": "set_model", "step": "review", "selector": OPUS, "effort": "medium"},
               {"kind": "set_model", "step": "build", "selector": DEEP, "effort": "high", "harness": "pi"}]
    assert propose(t, key, snap["revision"], changes) == {"status": "ready"}
    t.expect(".pa-carly-review", "medium · Claude Code", "high · Pi")
    t.click(".pa-action-apply-carly")
    t.click(".pa-action-toggle-carly")

    preview(t)
    save(t, SLUG)
    expected = graph()
    expected["steps"][0]["model"] = {"selector": DEEP, "effort": "high", "harness": "pi"}
    expected["steps"][1]["model"] = {"selector": OPUS, "effort": "medium", "harness": "claude-code",
                                     "backup": {"selector": SPARE, "effort": "low", "harness": "pi"}}
    assert stored(target) == expected, stored(target)
    t.view("models")
    t.expect(row, "Opus 5.6", "Claude Code", "Backup: other/spare · low · Pi")
    print("Tern harness: main model and backup on different harnesses round-trip; Carly keeps the harness and can use Pi.")

    # When one list fails, its own tab says so and the others still work.
    for name in ("claude", "pi"):
        script(work / "bin" / name, "exit 1\n")
    t.view("flow")
    t.click('[data-pa-step="review"]')
    t.click(".pa-inspector .pa-action-edit")
    t.click("#pa-model")
    t.click(".pa-model-refresh")
    t.expect(".pa-model-drawer", "Claude Code did not list its models.", "Custom selector (runs in Claude Code)")
    t.expect("#pa-model", "claude-opus-5-6", "Claude Code")
    harness_tab(t, "pi")
    t.expect(".pa-model-drawer", "Pi did not list its models.")
    harness_tab(t, "omp")
    t.expect(".pa-model-drawer", "Spare Model")
    print("Tern harness: a failed model list leaves the others in place and says why.")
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
